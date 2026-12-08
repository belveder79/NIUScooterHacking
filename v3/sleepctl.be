# sleepctl.be - deep sleep control for the scooter blinker ESP32 (needs firmware with USE_BERRY_ULP)
#
# Sleep:  hold Button1 (GPIO32) for 4 s, or no button press for IDLE_S (IDLE_TIMER_S after a timer wake)
# Wake:   press+release Button1 (ULP counts 2 edges), or the FALLBACK_S safety timer
# Safety: never sleeps in the first MIN_UP_MS after boot; aborts if Button1 is stuck low;
#         "Br persist.nosleep=true persist.save()" disables sleeping until set back to false
#
# Loaded from autoexec.be after BlinkerDriver.be

import gpio
import string
import ULP
import persist
import global

class SleepCtl
  static WAKE_GPIO    = 32      # Button1 = RTC_GPIO9 (must be an RTC capable pin)
  static FALLBACK_S   = 21600   # 6 h safety timer wake
  static IDLE_TIMER_S = 120     # idle time before sleeping again after a timer wake
  static IDLE_S       = 1800    # 30 min idle after button wake / power on / restart
  static MIN_UP_MS    = 60000
  # IDF "pulse counter" ULP example (same binary as runulp.be)
  static ULP_B64 = "dWxwAAwAzAAAABgAgwOAcg8AANA8AIBwEAAJggkBuC4wAMBwKAAAgAkB+C8PASByMADAcBAAQHIzA4ByDwAA0DMAAHAfAEByVABAgFMDgHJCA4ByDwAA0AsAAGgAAACwQwOAcg4AANAKAABycABAgBoAIHIOAABoAAAAsFMDgHJCA4ByDwAA0AsAAGgzA4ByDgAA0BoAAHIaAEByDgAAaGMDgHIOAADQGgAAcg4AAGhzA4ByDwAA0C8AIHC4AECAAAAAsDAAzCkQAEByuABAgAEAAJAAAACw"
  # ULP bss word offsets (text is 51 words)
  static M_NEXT  = 51           # next_edge
  static M_DCNT  = 52           # debounce_counter
  static M_DMAX  = 53           # debounce_max_count
  static M_EDGES = 54           # edge_count
  static M_WAKE  = 55           # edge_count_to_wake_up
  static M_IO    = 56           # rtc io number

  var busy

  def init()
    self.busy = false
    var idle = self.IDLE_S
    var rr = tasmota.cmd("Status 1", true)['StatusPRM']['RestartReason']
    if string.find(rr, "Deep Sleep") >= 0
      var edges = ULP.get_mem(self.M_EDGES) & 0xFFFF
      if edges < 2
        idle = self.IDLE_TIMER_S
        log(f"SLP: timer wake (edges {edges})", 2)
      else
        log(f"SLP: button wake (edges {edges})", 2)
      end
    else
      log(f"SLP: boot, reason '{rr}'", 2)
    end
    # The ULP keeps running after a wake (and across soft restarts) and keeps counting Button1 edges.
    # If the count hits the wake target while awake, the ULP waits and wakes the chip right after the
    # next sleep starts. Make the target unreachable until go() sets up a fresh run.
    ULP.set_mem(self.M_WAKE, 0xFFFF)
    tasmota.remove_rule("Button1#State=3", "sleepctl")
    tasmota.remove_rule("Button1#State", "sleepctl")
    tasmota.remove_rule("Button2#State", "sleepctl")
    tasmota.add_rule("Button1#State=3", / -> self.request(), "sleepctl")   # 4 s hold = sleep now
    tasmota.add_rule("Button1#State", / -> self.arm(self.IDLE_S), "sleepctl")
    tasmota.add_rule("Button2#State", / -> self.arm(self.IDLE_S), "sleepctl")
    self.arm(idle)
  end

  def arm(s)
    tasmota.remove_timer("sleepctl_idle")
    tasmota.set_timer(s * 1000, / -> self.request(), "sleepctl_idle")
    log(f"SLP: idle sleep in {s} s", 2)
  end

  def request()
    if self.busy return end
    if persist.find("nosleep", false)
      log("SLP: nosleep set, not sleeping", 2)
      self.arm(self.IDLE_S)                                   # keep checking, so clearing nosleep resumes sleeping
      return
    end
    if tasmota.millis() < self.MIN_UP_MS
      log("SLP: too soon after boot, sleeping in 60 s", 2)
      self.arm(60)
      return
    end
    self.busy = true
    tasmota.remove_timer("sleepctl_idle")
    var bd = global.BD
    if bd != nil bd.stop() end
    tasmota.set_power(0, false)
    tasmota.set_power(1, false)
    log("SLP: sleep requested, waiting for button release", 2)
    self.wait_release(0)
  end

  def wait_release(n)
    if gpio.digital_read(self.WAKE_GPIO) == 0                 # active low: still pressed
      if n >= 100
        log("SLP: button stuck low, abort", 2)
        self.busy = false
        self.arm(self.IDLE_S)
        return
      end
      tasmota.set_timer(100, / -> self.wait_release(n + 1))
      return
    end
    tasmota.set_timer(1500, / -> self.go())                   # debounce + let SaveData store power off
  end

  def go()
    if gpio.digital_read(self.WAKE_GPIO) == 0
      self.busy = false
      self.arm(self.IDLE_S)
      return
    end
    ULP.set_mem(self.M_WAKE, 0xFFFF)                          # no wake from a still running old ULP instance
    ULP.wake_period(0, 20000)                                 # ULP samples every 20 ms
    ULP.load(bytes().fromb64(self.ULP_B64))
    var rtc = ULP.gpio_init(self.WAKE_GPIO, 0)                # RTC_GPIO_MODE_INPUT_ONLY
    if rtc < 0
      log("SLP: wake gpio is not RTC capable", 1)
      self.busy = false
      return
    end
    ULP.set_mem(self.M_NEXT, 0)                               # idle high -> next edge is falling
    ULP.set_mem(self.M_DCNT, 3)
    ULP.set_mem(self.M_DMAX, 3)                               # 3 x 20 ms debounce
    ULP.set_mem(self.M_EDGES, 0)
    ULP.set_mem(self.M_WAKE, 2)                               # press + release
    ULP.set_mem(self.M_IO, rtc)
    ULP.run()
    log(f"SLP: deep sleep, wake on GPIO{self.WAKE_GPIO} or in {self.FALLBACK_S} s", 2)
    ULP.sleep(self.FALLBACK_S)                                # firmware latches relays OFF, timer = safety net
  end
end

SC = SleepCtl()
