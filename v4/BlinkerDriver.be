# Blinker driver for the e-scooter (Tasmota 16, Berry)
# Button1 (GPIO32) = left -> Relay1 (GPIO14), Button2 (GPIO33) = right -> Relay2 (GPIO16)
# Press a side: it flashes 10 times (about 9 s). Same side again: off at once.
# Other side while flashing: switches over.
# Needs SetOption73 1, otherwise Tasmota also toggles the relay on every press.

class BlinkerDriver
  static PERIOD_MS = 450        # on time = off time
  static STEPS     = 20         # 20 half periods = 10 flashes, about 9 s (must be even)
  var side                      # nil = off, 0 = left (Relay1), 1 = right (Relay2)
  var steps                     # half periods still to go

  def init()
    self.side = nil
    self.steps = 0
  end

  def start(side)
    self.stop()
    self.side = side
    self.steps = self.STEPS
    self.tick()
  end

  def tick()
    if self.side == nil return end
    if self.steps <= 0
      self.stop()
      return
    end
    tasmota.set_power(self.side, self.steps % 2 == 0)       # even = on, so it starts on and ends off
    self.steps -= 1
    tasmota.set_timer(self.PERIOD_MS, / -> self.tick(), "blinker")
  end

  def stop()
    tasmota.remove_timer("blinker")
    if self.side != nil tasmota.set_power(self.side, false) end
    self.side = nil
  end

  # idx = presses<<24 | level now<<16 | level before<<8 | button index; level 0 = pressed
  def button_pressed(cmd, idx)
    var index  = idx & 0xFF
    var before = (idx >> 8) & 0xFF
    var now    = (idx >> 16) & 0xFF
    if index > 1 || now == before return nil end  # Tasmota repeats the call every second: no change, ignore
    if now != 0 return nil end                    # act on press, not on release
    if self.side == index
      self.stop()                                 # same side again: off
    else
      self.start(index)                           # off or other side: blink this side
    end
    return nil    # let Tasmota keep counting presses/holds: sleepctl needs Button#State and the 4 s hold
  end
end

BD = BlinkerDriver()
tasmota.add_driver(BD)
