# sniff.be - listen-only tap on the dashboard <-> controller bus (see v4.md, dashboard sniffer)
#
# One receive-only UART per bus wire (default GPIO34 = green, GPIO35 = yellow; each wire
# through a Schottky diode, pull-up to 3.3 V and 1 kOhm). Nothing is ever sent. With one
# pin per wire, frames of both directions can't corrupt each other and the direction is
# known. One pin (diode-AND of both wires) still works, but loses frames when they overlap.
# The ESP32 has three UARTs: Tasmota's console UART0 (released once Berry opens a serial),
# the battery bus and these two.
#
# Frames are parsed like the battery bus (68 a1 a2 68 | ctrl | len | data+0x33 | cs | 16),
# any address is accepted. Data is stored with the 0x33 offset removed.
#
# Timeline: the last RING lines live in RAM, one per frame, with the millisecond
# timestamp at which the fast loop read them (5 ms resolution):
#   D<pin> <addr> <ctrl> <data>   frame on that pin ("--" = short frame without length)
#   R<pin> <hex>                  raw bytes while that pin had no valid frame for 2 s
#   B <ctrl> <len> / b <ctrl> <ms> ms   battery request seen / reply sent (from bms.be)
# Fetch with  http://<board>/sniff?s=<last seq>  (plain text, first line "# seq N lost M").
# http://<board>/sniff?k=1 lists each message type with count, gaps and last data.
#
# Off by default (input pins float without the pull-ups). Commands:
#   Sniff <0|1>            start/stop, kept over restarts
#   SniffPins <pin> [pin]  receive pins (default 34 35)
#   SniffBaud <baud> [8N1] change the line setting (default 38400 8E1)
#   SniffLog <0|1>         log data changes per message type (max 1 per second each)
#   SniffClear             clear timeline and counters
#
# Dashboard values (decoded from the frames, see PROTOCOL.md, dashboard bus): speed,
# throttle, brake levers and flags, light, walk mode, app settings (regen, cruise, kick start,
# dynamic mode, speed limit). Shown on the web page and in the JSON ("Dash"), and available
# to other scripts as SNIFF.dash (map), e.g. SNIFF.dash["brake_l"].
#
# Ride log: one line per power-on with distance (integrated speed), energy and charge (INA228
# via bms.be), max speed, Wh/km, SOC, lowest voltage, peak current; appended to /rides.csv
# when the scooter is switched off. Progress is saved every 60 s while moving, so a ride that
# ends with a power cut is written at the next start ("cut"). /rides.csv is moved to
# /rides_old.csv at 40 KB. Commands: RideLog (show the last lines), RideEnd (close the ride now).
#
# Guard: if battery replies go out later than 100 ms three times within 5 s while the sniffer
# runs (bms.be reports them), the sniffer switches itself off (also in persist). Not in the
# first 20 s after starting or 30 s after boot/wake, when Wi-Fi start-up delays replies anyway.

import string
import persist
import webserver
import global
import json

class SniffChan
  var pin, ser, buf, bytes_in, frames, bad, junk, last_valid
  var p_frames, p_junk, rate_f, rate_j      # frames/s and junk bytes/s over the last 2 s
  def init(pin)
    self.pin = pin
    self.clear()
  end
  def clear()
    self.buf = bytes()
    self.bytes_in = 0  self.frames = 0  self.bad = 0  self.junk = 0
    self.p_frames = 0  self.p_junk = 0  self.rate_f = 0.0  self.rate_j = 0
    self.last_valid = tasmota.millis()
  end
end

class DashSniff
  static RING = 250

  var chans, fl, on
  var ring, seq
  var keys                       # "pin addr ctrl len" -> [count, last_ms, gap_sum, gap_max, data, last_log]
  var warned, log_chg
  var slow_t, slow_n             # late battery replies (bms.be), stop after 3 within 5 s
  var start_ms                   # replies right after boot/wake are slow anyway (Wi-Fi): guard waits 20 s
  var dash                       # decoded dashboard values
  var ride, ride_saved           # current ride (map), last save to persist
  var rides_file                 # "/rides.csv" (old file: same name with "_old" before ".csv")
  var last_req, last_spd_ms, app_time   # register read pending; last speed frame; [epoch, millis] from the app

  def init()
    self.on = persist.find("snf_on", false)
    self.log_chg = persist.find("snf_log", true)
    self.make_chans()
    self.clear()
    self.fl = / -> self.fast()
    tasmota.add_driver(self)
    tasmota.add_cmd("Sniff",      / cmd, idx, pl -> self.cmd_on(pl))
    tasmota.add_cmd("SniffPins",  / cmd, idx, pl -> self.cmd_pins(pl))
    tasmota.add_cmd("SniffBaud",  / cmd, idx, pl -> self.cmd_baud(pl))
    tasmota.add_cmd("SniffLog",   / cmd, idx, pl -> self.cmd_log(pl))
    tasmota.add_cmd("SniffClear", / -> self.cmd_clear())
    tasmota.add_cmd("RideLog",    / -> self.cmd_ridelog())
    tasmota.add_cmd("RideEnd",    / -> self.cmd_rideend())
    self.rides_file = "/rides.csv"
    self.dash = {"speed": 0.0, "seen": 0}
    var lim = persist.find("dash_limit")
    if lim != nil self.dash["limit"] = lim end
    self.ride_recover()
    self.ride_reset()
    if tasmota.is_network_up() self.web_add_handler() end   # after BrRestart the event is not fired
    if self.on self.start() end
  end

  def make_chans()
    self.chans = []
    for p: persist.find("snf_pins", [34, 35]) self.chans.push(SniffChan(int(p))) end
  end

  def clear()
    for c: self.chans c.clear() end
    self.ring = []
    self.seq = 0
    self.keys = {}
    self.warned = false
  end

  def line_mode() return persist.find("snf_8n1", false) ? "8N1" : "8E1" end

  def start()
    var baud = persist.find("snf_baud", 38400)
    var mode = persist.find("snf_8n1", false) ? serial.SERIAL_8N1 : serial.SERIAL_8E1
    var pins = ""
    for c: self.chans
      c.ser = serial(c.pin, -1, baud, mode)
      pins += f" GPIO{c.pin}"
    end
    self.start_ms = tasmota.millis()
    tasmota.add_fast_loop(self.fl)
    log(string.format("SNF: listening on%s, %d %s", pins, baud, self.line_mode()), 2)
  end

  def stop()
    tasmota.remove_fast_loop(self.fl)
    for c: self.chans
      if c.ser != nil c.ser.close()  c.ser = nil end
    end
  end

  # one timeline line; also called from bms.be
  def mark(s)
    var line = f"{tasmota.millis()} {s}"
    self.seq += 1
    if size(self.ring) < self.RING
      self.ring.push(line)
    else
      self.ring[(self.seq - 1) % self.RING] = line
    end
  end

  def fast()
    try
      for c: self.chans
        if c.ser.available() > 0
          var b = c.ser.read()
          c.bytes_in += b.size()
          c.buf += b
          if c.buf.size() > 512 c.junk += c.buf.size()  c.buf = bytes() end
          self.parse(c)
          # no valid frame for 2 s: keep the raw bytes, to work out baud rate/parity
          if tasmota.millis() - c.last_valid > 2000 self.mark(f"R{c.pin} {b.tohex()}") end
        end
      end
    except .. as e, m
      log(f"SNF: {e} {m}", 1)
    end
  end

  # walks the buffer with an index and cuts it once at the end: junk costs one compare
  # per byte instead of a copy of the whole buffer
  def parse(c)
    var b = c.buf
    var n_b = b.size()
    var i = 0
    while n_b - i >= 6
      if b[i] != 0x68 || b[i + 3] != 0x68
        i += 1  c.junk += 1
        continue
      end
      var addr = string.format("%02X%02X", b[i + 1], b[i + 2])
      if b[i + 5] == 0x16 && b[i + 4] == ((0xD0 + b[i + 1] + b[i + 2]) & 0xFF)   # short frame, no length
        self.record(c, addr, -1, bytes())
        i += 6
        continue
      end
      var n = b[i + 5]
      if n > 100
        i += 1  c.junk += 1
        continue
      end
      if n_b - i < n + 8 break end
      var cs = 0
      for k: i .. i + n + 5 cs += b[k] end
      if (cs & 0xFF) == b[i + n + 6] && b[i + n + 7] == 0x16
        var d = bytes()
        for k: i + 6 .. i + n + 5 d.add((b[k] - 0x33) & 0xFF, 1) end
        self.record(c, addr, b[i + 4], d)
        i += n + 8
      else
        c.bad += 1
        i += 1
      end
    end
    c.buf = i > 0 ? b[i ..] : b
  end

  def totals()
    var t = [0, 0, 0, 0]                           # bytes, frames, bad, junk
    for c: self.chans
      t[0] += c.bytes_in  t[1] += c.frames  t[2] += c.bad  t[3] += c.junk
    end
    return t
  end

  # called from bms.be when a battery reply went out late while the sniffer runs
  def slow_reply(ms)
    var now = tasmota.millis()
    if now - self.start_ms < 20000 || now < 30000 return end
    if self.slow_t == nil || now - self.slow_t > 5000 self.slow_t = now  self.slow_n = 0 end
    self.slow_n += 1
    if self.slow_n >= 3
      self.stop()
      self.on = false
      persist.snf_on = false
      persist.save()
      var t = self.totals()
      log(f"SNF: stopped, battery replies slowed to {ms} ms (junk {t[3]}, bad {t[2]}); Sniff 1 to restart", 2)
    end
  end

  def record(c, addr, ctrl, d)
    var now = tasmota.millis()
    c.frames += 1
    c.last_valid = now
    var cs = "--"
    if ctrl >= 0 cs = string.format("%02X", ctrl) end
    var hex = d.tohex()
    self.mark(f"D{c.pin} {addr} {cs} {hex}")
    self.decode(addr, ctrl, d, now)
    var key = f"{c.pin} {addr} {cs} {d.size()}"
    var k = self.keys.find(key)
    if k == nil
      self.keys[key] = [1, now, 0, 0, hex, now]
      log(f"SNF: new message {key}: {hex}", 2)
      return
    end
    var g = now - k[1]
    k[0] += 1  k[1] = now  k[2] += g
    if g > k[3] k[3] = g end
    if hex != k[4]
      if self.log_chg && now - k[5] >= 1000
        log(f"SNF: {key} {hex}  (was {k[4]})", 2)
        k[5] = now
      end
      k[4] = hex
    end
  end

  def every_second()
    self.ride_tick()
    if !self.on return end
    if tasmota.millis() / 1000 % 2 == 0                 # live rates for the web page
      for c: self.chans
        c.rate_f = (c.frames - c.p_frames) / 2.0
        c.rate_j = (c.junk - c.p_junk) / 2
        c.p_frames = c.frames  c.p_junk = c.junk
      end
    end
    if self.warned return end
    for c: self.chans
      if c.frames == 0 && c.bytes_in > 50
        log(f"SNF: GPIO{c.pin}: {c.bytes_in} bytes but no valid frame; wrong baud/parity or weak signal? Raw bytes are in the timeline (R lines)", 2)
        self.warned = true
      end
    end
  end

  # ---------------------------------------------------------------- web
  def web_add_handler()
    webserver.on("/sniff", / -> self.page(), webserver.HTTP_GET)
  end

  def page()
    webserver.content_open(200, "text/plain")
    if webserver.has_arg("k")
      for c: self.chans
        webserver.content_send(f"# GPIO{c.pin}: frames {c.frames} bytes {c.bytes_in} bad {c.bad} junk {c.junk}\n")
      end
      webserver.content_send("# pin addr ctrl len: count avg_gap_ms max_gap_ms last_data\n")
      for key: self.keys.keys()
        var k = self.keys[key]
        var avg = k[0] > 1 ? k[2] / (k[0] - 1) : 0
        webserver.content_send(f"{key}: {k[0]} {avg} {k[3]} {k[4]}\n")
      end
    else
      var since = webserver.has_arg("s") ? int(webserver.arg("s")) : 0
      var first = self.seq - size(self.ring) + 1           # oldest line still held
      var from = since + 1 > first ? since + 1 : first
      var lost = from - (since + 1)
      webserver.content_send(f"# seq {self.seq} lost {lost} now {tasmota.millis()}\n")
      var out = ""
      for n: from .. self.seq
        out += self.ring[(n - 1) % self.RING] + "\n"
        if size(out) > 1000 webserver.content_send(out)  out = "" end
      end
      if size(out) > 0 webserver.content_send(out) end
    end
    webserver.content_close()
  end

  def web_sensor()
    if !self.on return end
    self.web_dash()
    for c: self.chans
      tasmota.web_send(string.format("{s}Bus GPIO%d{m}%.1f frames/s, %d junk B/s{e}", c.pin, c.rate_f, c.rate_j))
    end
  end

  # ---------------------------------------------------------------- dashboard values
  static def pct(v, lo, hi)
    var p = (v - lo) * 100 / (hi - lo)
    return p < 0 ? 0 : (p > 100 ? 100 : p)
  end

  def decode(addr, ctrl, d, now)
    var x = self.dash
    if addr == "21DE"
      if ctrl == 0x84 && d.size() >= 20
        if self.last_spd_ms != nil                 # distance: previous speed over the gap
          var dt = now - self.last_spd_ms
          if dt < 1000 self.ride["km"] += x["speed"] * dt / 3600000.0 end
        end
        self.last_spd_ms = now
        var spd = ((d[5] << 8) | d[6]) / 10.0
        x["speed"] = spd
        if spd > self.ride["vmax"] self.ride["vmax"] = spd end
        x["mode"] = d[0]
        x["light"] = (d[4] & 0x20) != 0
        x["motor"] = (d[10] << 8) | d[11]
        x["regen"] = d[14] & 0x03
        x["dynamic"] = (d[14] & 0x08) != 0
        x["kick"] = (d[15] & 0x02) == 0
        x["cruise"] = (d[15] & 0x04) != 0
        var f = d[19]
        x["driving"] = (f & 0x10) != 0
        x["brake_l"] = (f & 0x40) != 0
        x["brake_r"] = (f & 0x80) != 0
        x["walk"] = (f & 0x02) != 0
        x["seen"] = now
      elif ctrl == 0x04 && d.size() == 8
        x["throttle"] = self.pct((d[2] << 8) | d[3], 800, 3100)
        x["lever_l"] = self.pct((d[4] << 8) | d[5], 950, 3050)
        x["lever_r"] = self.pct((d[6] << 8) | d[7], 850, 2400)
      elif ctrl == 0x01 && d.size() == 1
        self.last_req = d[0]
      elif ctrl == 0x81 && d.size() == 2 && self.last_req == 0x3C
        self.set_limit((d[0] << 8) | d[1])
        self.last_req = nil
      elif ctrl == 0x03 && d.size() == 3 && d[0] == 0x3C
        self.set_limit((d[1] << 8) | d[2])
      end
    elif addr == "31CE" && ctrl == 0x06 && d.size() == 9 && d[0] == 0x03 && d[1] == 0x61
      # the app sets the battery clock: local time YY MM DD hh mm ss
      try
        var t = tasmota.strptime(string.format("20%02d-%02d-%02d %02d:%02d:%02d", d[3], d[4], d[5], d[6], d[7], d[8]),
                                 "%Y-%m-%d %H:%M:%S")
        if t != nil self.app_time = [t["epoch"], now] end
      except ..
      end
    end
  end

  def set_limit(v)
    var lim = v / 10.0
    if self.dash.find("limit") != lim
      self.dash["limit"] = lim
      persist.dash_limit = lim
      persist.save()
    end
  end

  def web_dash()
    var x = self.dash
    if tasmota.millis() - x["seen"] > 3000 return end
    var st = ""
    if x.find("driving") st += " driving" end
    if x.find("brake_l") st += " brake-L" end
    if x.find("brake_r") st += " brake-R" end
    if x.find("light") st += " light" end
    if x.find("walk") st += " walk-mode" end
    tasmota.web_send(string.format("{s}Speed{m}%.1f km/h (max %.1f){e}{s}Throttle / brakes{m}%d %%  L %d %%  R %d %%{e}{s}State{m}%s{e}",
                     x["speed"], self.ride["vmax"], x.find("throttle", 0), x.find("lever_l", 0), x.find("lever_r", 0),
                     size(st) > 0 ? st : " -"))
    var rg = ["off", "low", "medium", "high"]
    var lim = x.find("limit")
    tasmota.web_send(string.format("{s}Settings{m}regen %s, cruise %s, kick start %s, limit %s{e}",
                     rg[x.find("regen", 0)], x.find("cruise") ? "on" : "off", x.find("kick") ? "on" : "off",
                     x.find("dynamic") ? (lim != nil ? string.format("%.1f km/h", lim) : "on") : "off"))
    var r = self.ride
    tasmota.web_send(string.format("{s}This ride{m}%.2f km, %.1f Wh%s, %d min{e}", r["km"], r["wh"],
                     r["km"] > 0.2 ? string.format(" (%.1f Wh/km)", r["wh"] / r["km"]) : "", r["secs"] / 60))
  end

  def json_append()
    var x = self.dash
    if !self.on || tasmota.millis() - x["seen"] > 3000 return end
    var r = self.ride
    tasmota.response_append(string.format(',"Dash":{"Speed":%.1f,"Throttle":%d,"BrakeL":%d,"BrakeR":%d,"Light":%d,"Walk":%d,"Regen":%d,"Cruise":%d,"KickStart":%d,"Limit":%.1f,"Ride":{"Km":%.2f,"Wh":%.1f,"MaxKmh":%.1f,"Min":%d}}',
                            x["speed"], x.find("throttle", 0), x.find("brake_l") ? 1 : 0, x.find("brake_r") ? 1 : 0,
                            x.find("light") ? 1 : 0, x.find("walk") ? 1 : 0, x.find("regen", 0), x.find("cruise") ? 1 : 0,
                            x.find("kick") ? 1 : 0, x.find("dynamic") ? x.find("limit", 0.0) : 0.0,
                            r["km"], r["wh"], r["vmax"], r["secs"] / 60))
  end

  # ---------------------------------------------------------------- ride log
  def ride_reset()
    self.ride = {"km": 0.0, "wh": 0.0, "ah": 0.0, "vmax": 0.0, "secs": 0, "moving": 0,
                 "vmin": 99.0, "imax": 0.0, "soc0": -1.0, "soc1": -1.0, "t0": self.now_epoch()}
    self.ride_saved = tasmota.millis()
  end

  # board clock if set (survives deep sleep), else the time the app sent, else 0
  def now_epoch()
    var t = tasmota.rtc()["local"]
    if t > 1700000000 return t end
    if self.app_time != nil return self.app_time[0] + (tasmota.millis() - self.app_time[1]) / 1000 end
    return 0
  end

  def ride_tick()
    var b = global.BMS
    if b == nil || b.sleeping || !b.on return end
    var r = self.ride
    r["secs"] += 1
    r["wh"] += b.v * b.i / 3600.0
    r["ah"] += b.i / 3600.0
    if b.i > r["imax"] r["imax"] = b.i end
    if b.v > 20 && b.v < r["vmin"] r["vmin"] = b.v end
    if r["soc0"] < 0 r["soc0"] = b.soc end
    r["soc1"] = b.soc
    if r["t0"] == 0 r["t0"] = self.now_epoch() - r["secs"] end
    if self.dash["speed"] > 0.5 r["moving"] += 1 end
    if r["km"] > 0.05 && tasmota.millis() - self.ride_saved > 60000 && self.dash["speed"] > 0.5
      persist.ride = r                            # a power cut keeps this; written at the next start
      persist.save()
      self.ride_saved = tasmota.millis()
    end
  end

  def ride_line(r, why)
    var t0 = r["t0"] > 0 ? tasmota.time_str(r["t0"]) : "?"
    var wpk = r["km"] > 0.2 ? r["wh"] / r["km"] : 0.0
    var avg = r["moving"] > 0 ? r["km"] * 3600 / r["moving"] : 0.0
    return string.format("%s,%s,%d,%d,%.2f,%.1f,%.1f,%.1f,%.1f,%.2f,%.1f,%.1f,%.2f,%.1f\n",
                         t0, why, r["secs"] / 60, r["moving"] / 60, r["km"], avg, r["vmax"], r["wh"], wpk,
                         r["ah"], r["soc0"], r["soc1"], r["vmin"] < 90 ? r["vmin"] : 0.0, r["imax"])
  end

  def ride_write(line)
    try
      var size_now = 0
      try var f = open(self.rides_file, "r") size_now = f.size() f.close() except .. end
      if size_now > 40000
        import path
        var old = string.replace(self.rides_file, ".csv", "_old.csv")
        path.remove(old)
        path.rename(self.rides_file, old)
        size_now = 0
      end
      var f = open(self.rides_file, "a")
      if size_now == 0
        f.write("start,reason,minutes,moving_min,km,avg_kmh,max_kmh,wh,wh_per_km,ah,soc_start,soc_end,vmin,imax\n")
      end
      f.write(line)
      f.close()
      log("RIDE: " + line[0 .. size(line) - 2], 2)
    except .. as e, m
      log(f"RIDE: write failed {e} {m}", 1)
    end
  end

  # called from bms.be when the scooter switches off
  def ride_end(why)
    var r = self.ride
    if r["km"] >= 0.05 self.ride_write(self.ride_line(r, why)) end
    if persist.contains("ride") persist.remove("ride") persist.save() end
    self.ride_reset()
  end

  # a ride saved before a power cut (pack BMS cutoff, unplugged board)
  def ride_recover()
    var r = persist.find("ride")
    if r == nil return end
    try
      if r["km"] >= 0.05 self.ride_write(self.ride_line(r, "cut")) end
    except .. as e, m
      log(f"RIDE: recover failed {e} {m}", 1)
    end
    persist.remove("ride")
    persist.save()
  end

  def cmd_ridelog()
    var out = []
    try
      var f = open(self.rides_file, "r")
      var lines = string.split(f.read(), "\n")
      f.close()
      for k: (size(lines) > 6 ? size(lines) - 6 : 0) .. size(lines) - 1
        if size(lines[k]) > 0 out.push(lines[k]) end
      end
    except ..
    end
    tasmota.resp_cmnd('{"RideLog":' + json.dump(out) + '}')
  end

  def cmd_rideend()
    self.ride_end("cmd")
    tasmota.resp_cmnd_done()
  end

  # ---------------------------------------------------------------- commands
  def cmd_on(pl)
    if size(pl) > 0
      var want = int(pl) != 0
      persist.snf_on = want
      persist.save()
      if want && !self.on self.start() end
      if !want && self.on self.stop() end
      self.on = want
    end
    tasmota.resp_cmnd(string.format('{"Sniff":%d}', self.on ? 1 : 0))
  end

  def cmd_pins(pl)
    if size(pl) > 0
      var pins = []
      for p: string.split(pl, " ")
        if size(p) > 0 pins.push(int(p)) end
      end
      if size(pins) > 0
        if self.on self.stop() end
        persist.snf_pins = pins
        persist.save()
        self.make_chans()
        self.clear()
        if self.on self.start() end
      end
    end
    var s = ""
    for c: self.chans s += (size(s) > 0 ? "," : "") + str(c.pin) end
    tasmota.resp_cmnd('{"SniffPins":[' + s + ']}')
  end

  def cmd_baud(pl)
    if size(pl) > 0
      var a = string.split(pl, " ")
      persist.snf_baud = int(a[0])
      persist.snf_8n1 = size(a) > 1 && string.toupper(a[1]) == "8N1"
      persist.save()
      if self.on self.stop()  self.clear()  self.start() end
    end
    tasmota.resp_cmnd(string.format('{"SniffBaud":"%d %s"}', persist.find("snf_baud", 38400), self.line_mode()))
  end

  def cmd_log(pl)
    if size(pl) > 0
      self.log_chg = int(pl) != 0
      persist.snf_log = self.log_chg
      persist.save()
    end
    tasmota.resp_cmnd(string.format('{"SniffLog":%d}', self.log_chg ? 1 : 0))
  end

  def cmd_clear()
    self.clear()
    tasmota.resp_cmnd_done()
  end
end

SNIFF = DashSniff()
