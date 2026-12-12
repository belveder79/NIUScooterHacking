# ina228.be - INA228 power monitor (I2C) for the NIU BMS emulator
#
# Shunt in the XT60 + lead: positive current = discharge (pack -> scooter).
# The chip runs on the board's 3.3 V, which stays on in deep sleep, so the
# charge accumulator keeps counting while the ESP32 sleeps.
#
# Needs: I2C on GPIO21/22, Tasmota's INA219 driver off (I2cDriver14 0).

class INA228
  static ADDR      = 0x40
  static R_SHUNT   = 0.002        # ohm (board marked R002)
  static I_LSB     = 0.0002       # A per bit -> range +-104 A
  static BOVL_V    = 54.0         # bus over-voltage flag: only reached near a full charge
  static MARK      = 0x0001       # written to BUVL so we can tell "configured" from "fresh power-up"

  var w                           # wire object, nil if the chip is missing
  var fresh                       # true if the chip was (re)initialised at this boot
  var cal_gain                    # current correction factor (shunt tolerance), from persist

  def init()
    import persist
    self.cal_gain = persist.find("ina_gain", 1.0)
    self.w = tasmota.wire_scan(self.ADDR)
    if self.w == nil
      log("INA: no INA228 at 0x40", 1)
      return
    end
    var id = self.w.read(self.ADDR, 0x3F, 2)
    if (id & 0xFFF0) != 0x2280
      log(f"INA: unexpected device id {id:04X}", 1)
      self.w = nil
      return
    end
    self.fresh = (self.w.read(self.ADDR, 0x0F, 2) != self.MARK)
    if self.fresh
      self.setup()
    end
    log(self.fresh ? "INA: INA228 initialised, charge counter reset" : "INA: INA228 kept running, charge counter kept", 2)
  end

  def setup()
    var a = self.ADDR
    self.w.write(a, 0x00, 0x8000, 2)                  # reset (also clears the accumulators)
    tasmota.delay(2)
    self.w.write(a, 0x00, 0x0000, 2)                  # ADCRANGE 0 (+-163.84 mV), no delay
    self.w.write(a, 0x01, 0xFB6B, 2)                  # continuous bus+shunt+temp, 1052 us, 64x average
    self.w.write(a, 0x02, int(13107.2e6 * self.I_LSB * self.R_SHUNT + 0.5), 2)   # SHUNT_CAL
    self.w.write(a, 0x0E, int(self.BOVL_V / 0.003125), 2)                       # BOVL
    self.w.write(a, 0x0B, 0x8000, 2)                  # DIAG_ALRT: latch alert flags
    self.w.write(a, 0x0F, self.MARK, 2)               # BUVL marker
    tasmota.delay(250)                                # first 64x averaged conversion (~200 ms)
  end

  def ok() return self.w != nil end

  # signed 24 bit register, value in bits 23:4
  def s20(reg)
    var v = self.w.read(self.ADDR, reg, 3) >> 4
    if v >= 0x80000 v -= 0x100000 end
    return v
  end

  def voltage()  return (self.w.read(self.ADDR, 0x05, 3) >> 4) * 195.3125e-6 end
  def current()  return self.s20(0x04) * 312.5e-9 / self.R_SHUNT * self.cal_gain end
  def temp()     return self.w.read(self.ADDR, 0x06, 2) * 7.8125e-3 end

  # accumulated charge in coulombs since the chip's last reset (40 bit signed)
  def charge()
    var b = self.w.read_bytes(self.ADDR, 0x0A, 5)
    var hi = b[0]
    if hi >= 128 hi -= 256 end
    var lo = b.get(1, -4)
    var lor = real(lo)
    if lo < 0 lor += 4294967296.0 end
    return (hi * 4294967296.0 + lor) * self.I_LSB * self.cal_gain
  end

  # reads and clears the latched flags; returns true if the bus went over BOVL_V
  def took_full_charge()
    var d = self.w.read(self.ADDR, 0x0B, 2)
    return (d & 0x0010) != 0
  end
end

