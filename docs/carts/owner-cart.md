# Owner's cart: wiring and inputs

Living notes on how **this** cart is wired, as opposed to what the controller model or head unit
can do in general. These facts belong in the cart profile (`apps/cart_dash/assets/cart/cart_profile.json`),
which the input-mapping wizard will fill in for each cart. Tags: **verified** (seen on the cart),
**inferred**.

![The owner's cart: K706 head unit in the dash, beside the steering column](../photos/dash_in_cart.jpg)

## Identity

- Bintelli, "White 6-seater (2023)" per the cart profile; model not confirmed (Beyond assumed by research).
- Motor controller: EXCAR, variable table **TFW-P0301**, firmware 3.1, SWID 4, ConfigurationID 149,
  controller type (`MotorControllerNo`) 0. **verified**
- Pack: 8 × 6 V flooded lead-acid, 48 V nominal (cart profile). BMS CAN disabled, so BMS fields are
  placeholders. **verified** (`BmsCanCommEnable=0`)
- Controller link: FTDI FT232 cable `0403:6001` ("CC-CBL-EXCSE"), 38400 8N1. **verified**

## Inputs (from the input-mapping wizard, 2026-10-26; report in docs/controller/input-mapping-2026-10-26.md)

| Input | Source on this cart | Status |
|---|---|---|
| Parking brake | `DISignal` (502) bit 14, **active-low** (0 = set) | **verified** |
| Foot brake pedal | not sensed (no switch reaches the controller; pin 27 held high) | **verified** |
| Forward / Reverse | `FwdDI` / `RevDI` | **verified** |
| Throttle switch | `ThrottleDI` (pin 17) | **verified** |
| Throttle position | `ThroAI1` / `ThroOpening` | **verified** |
| Key on | not tested (wizard step 10 skipped) | open |

The controller's own hand-brake path (`HandBrakeDIPortSet=23`, `HandBrakeSwitchDI`, `HandBrakeState`)
does not follow the lever on this cart. Alarm 40 (HandBrake On Fault) fires with the lever set and
throttle pressed, so the interlock most likely reads the same physical input as `DISignal` bit 14.
**inferred**

## Lights

- Headlights, high beams and blinkers are a separate 12 V circuit (switch, flasher, lamps). Nothing
  light-related reaches the motor controller: the only light-related variable in TFW-P0301 is
  `LedOutPortSet`, an output. **verified** (table search)
- The head unit's illumination input (`sys.qf.vehicle.headlight_state`) read `false` with the lights
  on, so ILL is probably not wired. **verified** reading.
- Plan options:
  1. **Footwell / interior lights on the low-beam feed, with ILL on the same feed.** They come on
     with the headlights; the head unit sees "lights on"; Cart Dash can draw the lights on the stage
     art and switch to its night look. Side effect: the head unit drops to night brightness.
     One signal only (no high beam, no blinkers). Check the headlight circuit's fuse/switch rating
     (LED strips draw little).
  2. **Independent control via the relay box** (Waveshare 6-relay board): Cart Dash switches the
     footwell lights itself and therefore knows their state. Blinkers / high beams would need
     relay-box inputs (12 V → 3.3 V through a divider or optocoupler) to show on screen. The relay
     board's header pins are not meter-checked yet.

## Speakers (2026-10-26)

- With the K706 only one of the cart's two speakers plays; both played on the old radio.
- **The head unit's settings are not the cause.** In the vendor sound app, balance and fader are
  centred (`eq_page4_balance_data_value` 12.0,12.0) and loudness is off. **verified**
- **Sound-field test** (moving the vendor app's balance dot to each corner): the working speaker
  plays on the side opposite the one the UI shows. So left and right are swapped somewhere in
  the cart's speaker wiring. **verified (owner)**
- The silent speaker is still unexplained. The K706 drives each speaker with both wires live, so
  neither "–" may touch chassis ground or the other speaker's "–". The old radio may have
  tolerated a common ground. To check with the head unit unplugged: continuity from each speaker
  "–" wire to chassis ground (should be open), and from one "–" to the other (should be open).
