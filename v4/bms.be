# bms.be - NIU KQI3 battery (BMS) emulator for a third-party pack
#
# The controller polls the battery over UART (38400 8E1, address 31 CE) and refuses
# to run (Error 42) without answers. This script answers all five requests of the
# poll cycle (see PROTOCOL.md), with pack voltage, current and SOC from an
# INA228 in the XT60 + lead (ina228.be).
#
# Power: the controller's TX line is 0 V when the scooter is off and idle-high when
# it is on. The board sleeps until that line goes high (ULP.sleep_pin, ext0 wake,
# needs the patched firmware), and goes to sleep as soon as it has been low for
# OFF_LOW_MS. Booted with the scooter off (power-on, flashing): stays up MAINT_MS
# for Wi-Fi access first.
#
# SOC: counted from the INA228 charge register (discharge and regen). Charging goes
# through the pack's own charge port and is not measured, so:
#  - full charge: the INA228 latches a flag when the pack goes over 54.0 V while
#    the board sleeps -> SOC 100 % at the next wake
#  - partial charge: at wake the pack is at rest; if the voltage-based SOC is clearly
#    higher than the counted one, take it
#
# Since the last full charge it also keeps the Ah used (to measure the real
# capacity: charge full, ride down to ~42 V at rest, read UsedAh), the lowest
# voltage and the highest current. The board is fed from the pack output, so when
# the pack's own BMS cuts out the board dies with it: values are saved often while
# riding, and a run that ended without the line going low first counts as a cutoff.
#
# Timing: Berry only sees bytes when the fast loop runs, so the delay the controller
# sees is at most (loop gap + reply time). Both are logged once a minute, and the
# time from boot/wake to the first reply once. Tasmota calls the fast loop about every
# 5 ms (USE_BERRY_FAST_LOOP_SLEEP_MS), also while it waits out Sleep, so Sleep itself
# does not delay replies; long gaps mean something blocked the main loop (web page,
# flash write, tasmota.delay). No tasmota.delay() in the loop paths here.
#
# Commands: BmsCap <Ah>, BmsSoc <percent>, BmsGain <factor>, BmsNoSleep <0|1>,
#           BmsResetStats (clear UsedAh/Vmin/Imax/Cutoffs)

import gpio
import persist
import string
import ULP
import global

class NiuBms
  static RX          = 26                 # controller TX -> ESP32 (RTC pin, wake source)
  static TX          = 27                 # ESP32 -> controller RX
  static CELLS       = 13
  static OFF_LOW_MS  = 300                # line low this long = scooter off
  static MAINT_MS    = 120000             # stay up after a boot with the scooter off
  static REPLY_MS    = 5                  # reply delay after a request
  static FULL_V      = 54.0
  static R_PACK      = 0.15               # ohm, for resting-voltage compensation
  static TEMP_C      = 25                 # reported cell temperatures (no sensor)
  static SERIALNO    = "BK3HBB2X00000000" # 16 chars, made up
  static VERSION     = "K1D36V03K1D36V01"
  # resting cell voltage -> SOC (NMC/18650 typical)
  static OCV = [[3.20,0],[3.40,5],[3.48,10],[3.54,15],[3.58,20],[3.61,25],[3.63,30],
                [3.65,35],[3.67,40],[3.69,45],[3.71,50],[3.74,55],[3.77,60],[3.80,65],
                [3.84,70],[3.88,75],[3.92,80],[3.97,85],[4.02,90],[4.08,95],[4.15,100]]

  var ser, buf, ina, fl
  var v, i, q, soc, soc_ref, q_ref, cap
  var boot_ms, min_up_ms, low_since, last_frame, frames, pending, sleeping, last_save, lowv_s
  var on                                  # controller line active (scooter on)
  var used, q_used, vmin, imax, last_rec  # since last full charge: Ah used (at charge q_used), V min, A max
  var last_fast, gap_n, gap_sum, gap_max  # timing: interval between fast-loop calls
  var rep_n, rep_sum, rep_max, first_reply, tim_t, tim_last   # request parsed -> reply written
  var on_ms                               # line went high while awake (nil: measure from boot/wake)

  def init()
    self.boot_ms = tasmota.millis()
    self.last_save = self.boot_ms
    self.buf = bytes()
    self.pending = []
    self.frames = 0
    self.lowv_s = 0
    self.sleeping = false
    self.cap = persist.find("bms_cap", 20.0)
    self.used = persist.find("bms_used", 0.0)
    self.vmin = persist.find("bms_vmin", 99.0)
    self.imax = persist.find("bms_imax", 0.0)
    self.last_rec = 0
    self.tim_reset()
    self.tim_last = nil

    gpio.pin_mode(self.RX, gpio.INPUT)             # back from RTC mode after a wake
    var on = gpio.digital_read(self.RX) == 1
    self.min_up_ms = on ? 0 : self.MAINT_MS
    # Berry restart (BrRestart, script upload) or software restart (OTA, Restart 1) while on:
    # not a power loss, and the first reply is timed from here, not from boot
    var why = ""
    try why = str(tasmota.cmd("Status 1", true)["StatusPRM"]["RestartReason"]) except .. end
    var vm_restart = self.boot_ms > 10000
    var power_lost = !vm_restart && (string.find(why, "power on") >= 0 || string.find(why, "rownout") >= 0)
    if on && vm_restart self.on_ms = self.boot_ms end
    if persist.find("bms_on", false) && !power_lost
      log(string.format("BMS: restarted while the scooter was on (%s), not counted as a cutoff",
                        vm_restart ? "Berry restart" : why), 2)
    elif persist.find("bms_on", false)              # last run ended without "scooter off": power lost
      persist.bms_cutoffs = persist.find("bms_cutoffs", 0) + 1
      log(string.format("BMS: previous run ended while the scooter was on (cutoff %d), last %.2f V %.2f A",
                        persist.bms_cutoffs, persist.find("bms_last_v", 0.0), persist.find("bms_last_i", 0.0)), 2)
    end
    self.on = on
    persist.bms_on = on
    self.ser = serial(self.RX, self.TX, 38400, serial.SERIAL_8E1)

    self.ina = INA228()
    self.v = 0.0  self.i = 0.0  self.q = 0.0
    self.start_soc()
    self.q_used = self.q                           # counting of "used" continues from the saved value
    var st = on ? "scooter on" : "scooter off, staying up 120 s"
    log(string.format("BMS: %s; %.2f V %.2f A, SOC %.1f %%", st, self.v, self.i, self.soc), 2)

    self.fl = / -> self.fast()
    tasmota.add_fast_loop(self.fl)
    tasmota.add_driver(self)
    tasmota.add_cmd("BmsCap", / cmd, idx, pl -> self.cmd_cap(pl))
    tasmota.add_cmd("BmsSoc", / cmd, idx, pl -> self.cmd_soc(pl))
    tasmota.add_cmd("BmsGain", / cmd, idx, pl -> self.cmd_gain(pl))
    tasmota.add_cmd("BmsNoSleep", / cmd, idx, pl -> self.cmd_nosleep(pl))
    tasmota.add_cmd("BmsResetStats", / cmd, idx, pl -> self.cmd_reset_stats())
    persist.save()                                 # cutoff count and on-state
  end

  # ---------------------------------------------------------------- SOC
  def read()
    if !self.ina.ok() return end
    self.v = self.ina.voltage()
    self.i = self.ina.current()
    self.q = self.ina.charge()
  end

  def ocv_soc(v, i)
    var c = (v + i * self.R_PACK) / self.CELLS
    var t = self.OCV
    if c <= t[0][0] return 0.0 end
    for k: 1 .. size(t) - 1
      if c <= t[k][0]
        return t[k-1][1] + (c - t[k-1][0]) / (t[k][0] - t[k-1][0]) * (t[k][1] - t[k-1][1])
      end
    end
    return 100.0
  end

  def anchor(s, why)
    self.soc = s < 0 ? 0.0 : (s > 100 ? 100.0 : real(s))
    self.soc_ref = self.soc
    self.q_ref = self.q
    log(f"BMS: SOC set to {self.soc:.1f} % ({why})", 2)
    self.save()
  end

  def counted()
    return self.soc_ref - (self.q - self.q_ref) / (36.0 * self.cap)   # q in C, cap in Ah -> %
  end

  def start_soc()
    if !self.ina.ok()
      self.soc = 50.0
      log("BMS: no INA228, reporting 50 %", 1)
      return
    end
    self.read()
    if self.v < 20                                 # no valid measurement yet: don't anchor on it
      tasmota.delay(300)
      self.read()
    end
    var full = self.ina.took_full_charge()        # reads and clears the latched flag
    self.soc_ref = persist.find("bms_soc_ref")
    self.q_ref = persist.find("bms_q_ref")
    var o = self.ocv_soc(self.v, self.i)
    if self.ina.fresh || self.soc_ref == nil || self.q_ref == nil
      self.anchor(o, "from resting voltage, counter was reset")
    elif full
      persist.bms_cycles = persist.find("bms_cycles", 0) + 1
      self.reset_stats()
      self.anchor(100, "full charge while asleep")
    else
      self.soc = self.counted()
      if o > self.soc + 10
        self.anchor(o, f"charged while asleep, counted {self.soc:.1f} %")
      elif o < self.soc - 20
        self.anchor(o, f"resting voltage much lower than counted {self.soc:.1f} %")
      end
    end
  end

  def used_now()
    return self.used + (self.q - self.q_used) / 3600.0
  end

  def reset_stats()
    self.used = 0.0  self.q_used = self.q
    self.vmin = 99.0  self.imax = 0.0
    persist.bms_cutoffs = 0
  end

  def save()
    persist.bms_soc_ref = self.soc_ref
    persist.bms_q_ref = self.q_ref
    if self.q_used != nil                          # rebase, so a reset INA228 (q back to 0) loses nothing saved
      self.used = self.used_now()
      self.q_used = self.q
    end
    persist.bms_used = self.used
    persist.bms_vmin = self.vmin
    persist.bms_imax = self.imax
    persist.bms_last_v = self.v
    persist.bms_last_i = self.i
    persist.save()
    self.last_save = tasmota.millis()
  end

  def every_second()
    if self.sleeping || !self.ina.ok() return end
    self.read()
    self.soc = self.counted()
    # re-anchor only once the count has clearly run past the ends (keeps flash writes rare)
    if self.soc > 102 self.anchor(100, "counted above 100") end
    if self.soc < -2 self.anchor(0, "counted below 0") end
    self.soc = self.soc < 0 ? 0.0 : (self.soc > 100 ? 100.0 : self.soc)
    if self.v >= self.FULL_V && self.i > -0.5 && self.i < 0.5 && self.soc < 99
      self.reset_stats()
      self.anchor(100, "full voltage at rest")
    end
    # pack nearly empty: don't let the dashboard show more than the voltage allows
    if self.v < 40.5 && self.soc > 2
      self.lowv_s += 1
      if self.lowv_s >= 10 self.anchor(2, "pack voltage below 40.5 V") self.lowv_s = 0 end
    else
      self.lowv_s = 0
    end
    # records since the last full charge; save at once on a new low under 46 V or a new
    # current peak (the pack's BMS may cut out next), at most every 10 s
    var now = tasmota.millis()
    var rec = false
    if self.v > 20 && self.v < self.vmin
      rec = self.v < 46.0 && self.v < self.vmin - 0.2
      self.vmin = self.v
    end
    if self.i > self.imax
      rec = rec || self.i > self.imax + 1.0
      self.imax = self.i
    end
    var every = (self.on && self.i > 1.0) ? 60000 : 300000   # riding: save every minute
    if (rec && now - self.last_rec > 10000) || now - self.last_save > every
      if rec self.last_rec = now end
      self.save()
    end
  end

  # ---------------------------------------------------------------- protocol
  def identity()
    var b = bytes("013103015555555501")
    b += bytes().fromstring(self.SERIALNO)
    b += bytes("2A291E21260519")
    b += bytes().fromstring("ZF772")
    b += bytes("ECF1012F")
    return b                                       # 41 bytes, registers 0x00..0x28
  end

  def status()
    var b = bytes()
    var cur = self.i > 0 ? int(self.i * 10 + 0.5) : 0          # discharge current, 0.1 A (unit unconfirmed)
    b.add(int(self.cap * 1000), -2)                             # full-charge capacity, mAh (guess)
    b.add(int(persist.find("bms_cycles", 0)), -2)               # cycle count (guess)
    b.add(int(self.v * 10 + 0.5), -2)                           # pack voltage, 0.1 V
    b.add(0, -2)                                                # charge current (not measured)
    b.add(cur > 0xFFFF ? 0xFFFF : cur, -2)
    b.add(int(self.soc + 0.5), 1)                               # SOC %
    b.add(0, 1)
    b.add(1, 1)                                                 # state 1 = discharging/idle, never "charging"
    b.add(0xFF, 1)
    for k: 0 .. 4 b.add(self.TEMP_C, 1) end
    var mv = int(self.v * 1000 / self.CELLS + 0.5)
    for k: 0 .. self.CELLS - 1 b.add(mv, -2) end
    return b                                       # 45 bytes, registers 0x29..0x55
  end

  def tim_reset()
    self.gap_n = 0  self.gap_sum = 0  self.gap_max = 0
    self.rep_n = 0  self.rep_sum = 0  self.rep_max = 0
    self.tim_t = tasmota.millis()
  end

  # once a minute while requests come in: log and keep the last window for the JSON
  def tim_report()
    if self.rep_n == 0 || self.gap_n == 0 return end
    var r = {"LoopAvg": self.gap_sum / self.gap_n, "LoopMax": self.gap_max,
             "ReplyAvg": self.rep_sum / self.rep_n, "ReplyMax": self.rep_max,
             "Worst": self.gap_max + self.rep_max, "Replies": self.rep_n}
    self.tim_last = r
    log(string.format("BMS: timing %d replies: loop avg %d max %d ms, reply avg %d max %d ms, worst case ~%d ms",
                      r["Replies"], r["LoopAvg"], r["LoopMax"], r["ReplyAvg"], r["ReplyMax"], r["Worst"]), 2)
  end

  def queue(ctrl, data)
    var f = bytes("6831CE68")
    f.add(ctrl, 1)
    f.add(data.size(), 1)
    for k: 0 .. data.size() - 1 f.add((data[k] + 0x33) & 0xFF, 1) end
    var cs = 0
    for k: 0 .. f.size() - 1 cs += f[k] end
    f.add(cs & 0xFF, 1)
    f.add(0x16, 1)
    var now = tasmota.millis()
    self.pending.push([now + self.REPLY_MS, f, now])
  end

  def handle(ctrl, d)
    self.last_frame = tasmota.millis()
    self.frames += 1
    var sn = global.SNIFF                          # dashboard sniffer timeline (sniff.be)
    if sn != nil && sn.on sn.mark(string.format("B %02X %d", ctrl, d.size())) end
    if ctrl == 0x02 && d.size() == 2
      var regs = self.identity() + self.status()
      var s = d[0]  var c = d[1]
      if c > 0 && s + c <= regs.size()
        self.queue(0x82, regs[s .. s + c - 1])
      else
        self.queue(0xC2, bytes("4D"))
      end
    elif ctrl == 0x07 && d.size() == 2
      var ver = bytes().fromstring(self.VERSION)
      var s = d[0]  var c = d[1]
      if c > 0 && s + c <= ver.size() self.queue(0x87, ver[s .. s + c - 1]) else self.queue(0xC7, bytes("4D")) end
    elif ctrl == 0xCF
      self.queue(0x8F, bytes("4D"))
    elif ctrl == 0x06 && d.size() == 3
      var t = tasmota.time_dump(tasmota.rtc()["local"])
      var r = d.copy()
      r.add(t["year"] % 100, 1)  r.add(t["month"], 1)  r.add(t["day"], 1)
      r.add(t["hour"], 1)        r.add(t["min"], 1)    r.add(t["sec"], 1)
      self.queue(0x86, r)
    end
  end

  def parse()
    var b = self.buf
    while b.size() >= 6
      if b[0] != 0x68 || b[1] != 0x31 || b[2] != 0xCE || b[3] != 0x68
        b = b[1 ..]
        continue
      end
      var ctrl = b[4]
      if ctrl == 0xCF && b[5] == 0x16                # short frame without length
        self.handle(0xCF, bytes())
        b = b[6 ..]
        continue
      end
      var n = b[5]
      if n > 64
        b = b[1 ..]
        continue
      end
      if b.size() < n + 8 break end                  # wait for the rest
      var cs = 0
      for k: 0 .. n + 5 cs += b[k] end
      if (cs & 0xFF) == b[n + 6] && b[n + 7] == 0x16
        var d = bytes()
        for k: 6 .. n + 5 d.add((b[k] - 0x33) & 0xFF, 1) end
        self.handle(ctrl, d)
        b = b[n + 8 ..]
      else
        b = b[1 ..]
      end
    end
    self.buf = b
  end

  # ---------------------------------------------------------------- loop
  def fast()
    if self.sleeping return end
    try
      var now = tasmota.millis()
      if self.last_fast != nil
        var g = now - self.last_fast
        self.gap_n += 1  self.gap_sum += g
        if g > self.gap_max self.gap_max = g end
      end
      self.last_fast = now
      if self.ser.available() > 0
        self.buf += self.ser.read()
        if self.buf.size() > 512 self.buf = bytes() end
        self.parse()
      end
      # send due replies (non-blocking: Tasmota calls the fast loop about every 5 ms,
      # also during the Sleep wait, so a reply goes out 5-10 ms after the request)
      while size(self.pending) > 0 && now >= self.pending[0][0]
        self.ser.write(self.pending[0][1])
        var d = tasmota.millis() - self.pending[0][2]
        var sn = global.SNIFF
        if sn != nil && sn.on
          sn.mark(string.format("b %02X %d ms", self.pending[0][1][4], d))
          if d > 100 sn.slow_reply(d) end                # sniffer must never slow the replies much
        end
        self.rep_n += 1  self.rep_sum += d
        if d > self.rep_max self.rep_max = d end
        if self.first_reply == nil
          var base = self.on_ms != nil ? self.on_ms : 0
          self.first_reply = tasmota.millis() - base
          log(string.format("BMS: first reply %d ms after %s", self.first_reply,
                            self.on_ms != nil ? "scooter on" : "boot/wake"), 2)
        end
        self.pending.remove(0)
      end
      if now - self.tim_t >= 60000
        self.tim_report()
        self.tim_reset()
      end
      # scooter off = controller line low for OFF_LOW_MS (UART bits are far shorter)
      if gpio.digital_read(self.RX) == 1
        self.low_since = nil
        if !self.on
          self.on = true
          self.on_ms = now          # board was already awake: time the first reply from here
          self.first_reply = nil
          persist.bms_on = true
          self.save()
          log("BMS: scooter on", 2)
        end
      elif self.low_since == nil
        self.low_since = now
      elif now - self.low_since >= self.OFF_LOW_MS && now - self.boot_ms >= self.min_up_ms
        if self.on
          self.on = false
          persist.bms_on = false
          self.save()
          var sn = global.SNIFF                      # close the ride record (sniff.be)
          if sn != nil sn.ride_end("off") end
        end
        if persist.find("nosleep", false)
          self.low_since = nil
          self.min_up_ms = now - self.boot_ms + 60000       # ask again in a minute
          log("BMS: scooter off, nosleep set, staying awake", 2)
        else
          self.go_sleep()
        end
      end
    except .. as e, m
      log(f"BMS: {e} {m}", 1)
    end
  end

  def go_sleep()
    self.sleeping = true
    tasmota.remove_fast_loop(self.fl)
    var bd = global.BD
    if bd != nil bd.stop() end
    tasmota.set_power(0, false)
    tasmota.set_power(1, false)
    if self.ina.ok()
      self.read()
      self.soc = self.counted()
      self.save()
      self.ina.took_full_charge()                   # clear flags raised while riding (regen)
    end
    log(f"BMS: scooter off after {self.frames} requests, SOC {self.soc:.1f} %, sleeping until it is on again", 2)
    tasmota.set_timer(200, / -> ULP.sleep_pin(self.RX, 1))   # wakes at once if the line is high again
  end

  # ---------------------------------------------------------------- UI / commands
  def web_sensor()
    var vmin = self.vmin < 90 ? string.format("%.2f V", self.vmin) : "-"
    tasmota.web_send(string.format("{s}Battery{m}%.2f V  %.2f A{e}{s}Battery SOC{m}%.1f %% of %.1f Ah{e}",
                                   self.v, self.i, self.soc, self.cap))
    tasmota.web_send(string.format("{s}Since full charge{m}%.2f Ah used{e}{s}Lowest / peak{m}%s  %.1f A{e}{s}Cutoffs while on{m}%d{e}",
                                   self.used_now(), vmin, self.imax, persist.find("bms_cutoffs", 0)))
  end

  def json_append()
    tasmota.response_append(string.format(',"BMS":{"Voltage":%.2f,"Current":%.3f,"SOC":%.1f,"Capacity":%.1f,"UsedAh":%.3f,"Vmin":%.2f,"Imax":%.2f,"Cutoffs":%d,"Requests":%d',
                                          self.v, self.i, self.soc, self.cap, self.used_now(),
                                          self.vmin < 90 ? self.vmin : 0.0, self.imax, persist.find("bms_cutoffs", 0), self.frames))
    var t = self.tim_last
    if t != nil
      tasmota.response_append(string.format(',"Timing":{"LoopAvg":%d,"LoopMax":%d,"ReplyAvg":%d,"ReplyMax":%d,"Worst":%d,"FirstReply":%d}',
                                            t["LoopAvg"], t["LoopMax"], t["ReplyAvg"], t["ReplyMax"], t["Worst"],
                                            self.first_reply != nil ? self.first_reply : -1))
    end
    tasmota.response_append('}')
  end

  def cmd_cap(pl)
    if size(pl) > 0
      persist.bms_cap = real(pl)
      self.cap = persist.bms_cap
      self.anchor(self.soc, "capacity changed")
    end
    tasmota.resp_cmnd(string.format('{"BmsCap":%.2f}', self.cap))
  end

  def cmd_soc(pl)
    if size(pl) > 0 self.anchor(real(pl), "set by command") end
    tasmota.resp_cmnd(string.format('{"BmsSoc":%.1f}', self.soc))
  end

  def cmd_gain(pl)
    if size(pl) > 0
      persist.ina_gain = real(pl)
      persist.save()
      self.ina.cal_gain = persist.ina_gain
    end
    tasmota.resp_cmnd(string.format('{"BmsGain":%.4f}', self.ina.cal_gain))
  end

  def cmd_reset_stats()
    self.reset_stats()
    self.save()
    tasmota.resp_cmnd_done()
  end

  def cmd_nosleep(pl)
    if size(pl) > 0
      persist.nosleep = (int(pl) != 0)
      persist.save()
    end
    tasmota.resp_cmnd(string.format('{"BmsNoSleep":%d}', persist.find("nosleep", false) ? 1 : 0))
  end
end

BMS = NiuBms()
