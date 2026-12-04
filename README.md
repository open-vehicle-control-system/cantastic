# Cantastic

Cantastic is an Elixir library to interact with CAN/Bus via lib_socket_can (Linux only).
It does all the heavy lifting of parsing the incoming frames and sending the outgoing ones at the right frequencies.

RAW and ISOTP modes are currently supported, BCM (Broadcast Manager) support is planned.

Diagnostic codecs for OBD2, KWP2000 and UDS are also included on top of the
plain CAN stack — see the [diagnostics section](#obd2--kwp2000--uds-diagnostics)
below for the full list of supported services and how to use them on a
real vehicle.

## Installation

in the `mix.exs` file:

```elixir
def deps do
  [{:cantastic, "~> 1.0.1"}]
end
```

By default Cantastic starts with your application and brings every configured
CAN interface up before it finishes starting. If the adapter may be missing -
a USB CAN adapter that is unplugged, say - that stops your release from booting.
To decide yourself when Cantastic starts, mark the dependency `runtime: false`
and start `Cantastic.Supervisor` under your own supervisor:

```elixir
children = [
  Cantastic.Supervisor
]
```

A Mix release leaves `runtime: false` dependencies out, so add
`applications: [cantastic: :load]` to the release configuration as well.

`Cantastic.Supervisor` accepts `:max_restarts` and `:max_seconds`. With
`max_restarts: 0`, a crash anywhere in Cantastic - a receiver losing its socket
when the adapter is unplugged, say - stops the whole tree, so your supervisor
sees the failure and decides what to do about it.

## OTP App Configuration

### Example

```elixir
config :cantastic,
  can_network_mappings: "ovcs:vcan0,leaf_drive:vcan1,polo_drive:vcan2",
  setup_can_interfaces: true,
  otp_app: :vms_core,
  priv_can_config_path: "can/vms.yml",
  enable_socketcand: true,
  socketcand_ip_interface: "wlan0"
```

## Description

Cantastic supports the following configuration options:

| Key | Description | Default value |
|-----|-------------|---------------|
| `:can_network_mappings` | A comma separated list of can network names and related interfaces. |  |
| `:setup_can_interfaces`| Wheher Cantastic should setup the CAN interfaces. It requires the Elixir user to have the approriate rights (usually the case for Nerves hosts). | `false` |
| `:setup_can_interface_attempts` | How many times Cantastic tries to set an interface up before giving up and crashing. Retries are 0.5 seconds apart (1 second for `vcan`). Use `1` to fail at once and leave retrying to your supervisor. | `40` |
| `:otp_app` | The name of the OTP app owning the priv directory where the can config file is stored |  |
| `:priv_can_config_path` | The relative path where the Yaml config file is located. May also be a **list** of paths — each file is read and same-named networks are merged (emitted/received frame lists concatenated and deduplicated). Useful when a single BEAM hosts multiple sides (e.g. running VMS + infotainment in one local-dev process). |  |
| `:enable_socketcand` | Wheter Cantastic should start the socketcand server on all configured interfaces. This allows to remotely access the CAN interfaces for debugging.| `false` |
| `:socketcand_ip_interface` | The IP interface on which socketcand should listen to. | `"eth0"` |

## YAML configuration file

Cantastic requires you to define a YAML file describing the frames to be sent and received and how to interpret them.
This allows you to declaratively define your CAN networks in a clear and maintainable format.

### Example

```yaml
---
can_networks:
  ovcs:
    bitrate: 500000
    emitted_frames:
      - name: contactors_status_request
        id: 0x100
        frequency: 20
        signals:
          - name: main_negative_contactor_enabled
            kind: enum
            value_start: 0
            value_length: 8
            mapping:
              0x00: false
              0x01: true
          - name: main_positive_contactor_enabled
            kind: enum
            value_start: 8
            value_length: 8
            mapping:
              0x00: false
              0x01: true
    received_frames:
      - name: car_controls_status
        id: 0x200
        frequency: 10
        signals:
          - name: raw_max_throttle
            kind: integer
            value_start: 0
            value_length: 16
          - name: raw_throttle
            kind: integer
            value_start: 16
            value_length: 16
          - name: requested_gear
            kind: enum
            value_start: 48
            value_length: 8
            mapping:
              0x00: drive
              0x01: neutral
              0x02: reverse
              0x03: parking
```

### Detailed YAML file structure:

#### Top level property

| Key | Description | Required | Default value |
|-----|-------------|----------|---------------|
| `:can_networks` | a map of can networks to connect to in the form `network_name: {...network definitions...}` | True | |

#### Network properties

| Key | Description | Required | Default value |
|-----|-------------|----------|---------------|
| `:bitrate` | The CAN network speed in bits per seconds. | True |  |
| `:emitted_frames` | An array of frame definitions. | False | [] |
| `:received_frames` | An array of frame definitions.  | False | [] |
| `:obd2_requests` | An array of OBD2 request definitions. | False | [] |

##### Example

```YAML
#  my_vehicle.yml
---
can_networks:
  my_network:
    bitrate: 500000
    emitted_frames:
      - name: frame1
      - .....
    received_frames:
      - name: frame2
        ....
    obd2_requests:
      - name: request1
      - ....
```

#### Frame definitions

| Key | Description | Required | Default value |
|-----|-------------|----------|---------------|
| `:id` | The CAN Frame ID: 11 bits (up to 0x7FF), or 29 bits when `:extended` is true | True | |
| `:extended` | Whether the frame uses the 29-bit identifier format (CAN 2.0B "extended frame"). Standard and extended frames coexist on one bus, and a standard and an extended frame with the same numeric id are two different frames | False | false |
| `:remote_transmission_request` | Whether the frame is a remote transmission request, asking whoever owns the id to send the matching data frame. A remote transmission request carries no data, so it cannot define signals (see below) | False | false |
| `:name` | The CAN Frame name, will be used in your own code to reference it | True |  |
| `:frequency` | The frequency is milliseconds at which the frame should be emitted/is expected to be received | True for emitted frames, False for received frames |  |
| `:allowed_frequency_leeway` | The tolerance in milliseconds to be added to the frequency by the `Cantastic.ReceivedFrameWatcher` when monitoring the frame frequency | False | 10 |
| `:allowed_missing_frames` | The number of missed frames before `Cantastic.ReceivedFrameWatcher` should send `handle_missing_frame` messages to subscribers | False | 5 |
| `:allowed_missing_frames_period` | Timeframe in milliseconds during which `Cantastic.ReceivedFrameWatcher` is counting the number of missing frames | False | 5_000 |
| `:required_on_time_frames` | The number of frames received at the expected frequency to consider a frame back to 'normal' | false | 5 |
| `:signals` | An array of signals to be interpreted in this frame | False | [] |
| `:anchors` | Ignored by Cantastic. A place to define YAML anchors (`&name`) that the frame's signals reuse through merge keys (`<<: *name`) | False | |


##### Example

```YAML
---
can_networks:
  my_network:
    bitrate: 500000
    received_frames:
      - name: frame1
        id: 0x100
        frequency: 20
        signals:
          - name: signal1
            ....
          - name: signal1
            ....
```

#### Remote transmission requests

A device that answers a poll rather than broadcasting on its own uses a remote
transmission request: you send a frame with the remote transmission request bit
set and no data, and the node owning that id replies with the matching data
frame. The request and the reply share an identifier, so they are declared as
two frames with the same `:id` — the request under `emitted_frames` with
`remote_transmission_request: true`, the reply under
`received_frames` with the signals on it.

```YAML
can_networks:
  drive:
    bitrate: 250000
    emitted_frames:
      - name: get_encoder_estimates_request
        id: 0x129
        remote_transmission_request: true
        frequency: 20
    received_frames:
      - name: encoder_estimates
        id: 0x129
        frequency: 20
        signals:
          - name: position
            kind: float
            value_start: 0
            value_length: 32
```

Enabling the emitter polls at its `:frequency`; subscribers to the received
frame get the replies, and `Cantastic.ReceivedFrameWatcher` reports a node that
stops answering. `Cantastic.Emitter.send_frame/2` sends a single request.

Frames are keyed by their full SocketCAN `can_id`, which includes the remote
transmission request bit, so a remote request and the data frame answering it
never collide. A remote request arriving from another node is delivered like
any other frame, with `:remote_transmission_request` set and an empty
`:raw_data`; its `:byte_number` is the number of bytes
being asked for.

#### Signal definitions

| Key | Description | Required | Default value |
|-----|-------------|----------|---------------|
| `:name` | The signal name, will be used in your own code to reference it | True |  |
| `:value_start` | The bit number where the raw signal starts | True | |
| `:value_length` | The number of bits to use for this signal | True | |
| `:kind` | The type of value to be returned, one of: `"decimal"`, `"float"`, `"integer"`, `"static"`, `"enum"`, `"checksum"` (see below) | False | `"decimal"` |
| `:precision` | The precision to which a decimal signal should be rounded to | False | 2 |
| `:sign` | Wheter the signal should be interpreted as a signed or unsigned integer | False | `"unsigned"` |
| `:endianness` | The endianness to be used to interpret the signal | False | `"little"` |
| `:mapping` | For `"enum"` values, a map for each integer value | False | {} |
| `:unit` | An informational unit related to the signal's value | False | |
| `:scale` | A decimal scale to be applied on the raw value, defined as a string in YAML | False | "1" |
| `:offset` | A decimal offset to be applied on the raw value, defined as a string in YAML  | False | "0" |
| `:value` | For `"static"` values, the integer raw representation to be used  | False | |

##### Example

```YAML
---
can_networks:
  my_network:
    bitrate: 500000
    received_frames:
      - name: frame1
        id: 0x100
        frequency: 20
        signals:
          - name: decimal_signal
            value_start: 0
            value_length: 8
            kind: decimal
            precision: 3
            sign: signed
            endianness: big
            scale: "0.3444"
            offset: "30"
          - name: boolean_signal
            value_start: 8
            value_length: 1
            kind: enum
            mapping:
              0x00: false
              0x01: true
          - name: static_signal
            value_start: 9
            value_length: 8
            kind: static
            value: 0xAB

```

##### Float signals

A signal of kind `"float"` is an IEEE-754 binary value on the wire, as used by
motor controllers and other devices that send raw C floats. Its `value_length`
must be 16, 32 or 64, and its value is a native Elixir float rather than a
`Decimal`. `endianness` applies as it does to the other kinds; `sign` and
`precision` do not, since the format carries its own sign and the value is not
rounded.

`scale` and `offset` are applied as they are elsewhere, so the defaults of 1 and
0 leave the wire value untouched.

The BEAM has no float term for NaN or infinity, so those encodings are carried
as the atoms `:nan`, `:infinity` and `:negative_infinity`. A received frame
decodes them to those atoms, and an emitter accepts them in place of a number.
Both NaN encodings decode to `:nan`; emitting it produces a quiet NaN. `scale`
and `offset` are not applied to a non-finite value.

```YAML
received_frames:
  - name: encoder_estimates
    id: 0x129
    signals:
      - name: position
        kind: float
        value_start: 0
        value_length: 32
        endianness: little
        unit: turns
      - name: velocity
        kind: float
        value_start: 32
        value_length: 32
        endianness: little
        unit: turns/s
```

##### Checksum signals

An emitted frame can declare at most one signal of kind `"checksum"`. In the emitter's data, the value for that signal is a function: it receives the frame's raw data built from all the other signals (a bitstring without the checksum bits) and returns an integer. That integer is encoded with the signal's `value_length`, `endianness`, `sign`, `scale` and `offset`, then inserted at `value_start`.

A received frame decodes its checksum signal as an integer, like an `"integer"` signal. Cantastic does not verify it: comparing it with the frame's data is the receiver's job.

```YAML
emitted_frames:
  - name: frame_with_crc
    id: 0x200
    frequency: 10
    signals:
      - name: counter
        kind: integer
        value_start: 0
        value_length: 8
      - name: crc
        kind: checksum
        value_start: 8
        value_length: 8
```

```elixir
Cantastic.Emitter.configure(:my_network, "frame_with_crc", %{
  parameters_builder_function: :default,
  initial_data: %{
    "counter" => 0,
    "crc" => fn <<counter>> -> Bitwise.bxor(counter, 0xFF) end
  },
  enable: true
})
```

#### OBD2 request definitions

Per-request keys; for the full list of supported modes (OBD2 / KWP2000 /
UDS) and the brand-specific extension pattern, see the
[OBD2 / KWP2000 / UDS diagnostics](#obd2--kwp2000--uds-diagnostics)
section above and the
[`Cantastic.OBD2`](https://hexdocs.pm/cantastic/Cantastic.OBD2.html)
module documentation.

| Key | Description | Required | Default value |
|-----|-------------|----------|---------------|
| `:name` | The OBD2 Request name, will be used in your own code to reference it | True |  |
| `:request_frame_id` | The CAN Frame ID to be used for the OBD2 request | True | |
| `:response_frame_id` | The CAN Frame ID of the frame used for the response | True | |
| `:frequency` | The frequency is milliseconds at which the request should be emitted. An enabled request is sent once immediately, then at this frequency | True |  |
| `:mode` | The OBD2 mode to be used | True |  |
| `:parameters` | An array of parameters to be interpreted in this request | False | [] |
| `:options` | A map of service-specific knobs (e.g. `session_type`, `routine_id`, `group_of_dtc`, `data`, `sub_function`, `status_mask`, `reset_type`). See the per-mode reference in `Cantastic.OBD2`. | False | `{}` |
| `:anchors` | Ignored by Cantastic. A place to define YAML anchors (`&name`) that the request's parameters reuse through merge keys (`<<: *name`) | False | |

##### Example

```YAML
---
can_networks:
  my_network:
    bitrate: 500000
    obd2_requests:
      - name: obd2_request1
        request_frame_id: 0x7DF
        response_frame_id: 0x7E8
        frequency: 20
        mode: 0x01
        parameters:
          - name: parameter1
            ....
```

#### OBD2 parameters definitions

| Key | Description | Required | Default value |
|-----|-------------|----------|---------------|
| `:name` | The parameter name, will be used in your own code to reference it | True |  |
| `:kind` | The type of value to be returned, one of: `"decimal"`, `"integer"`, `"ascii"`, `"bytes"` | False | `"decimal"` |
| `:precision` | The precision to which a decimal parameter should be rounded to | False | 2 |
| `:sign` | Wheter the parameter should be interpreted as a signed or unsigned integer | False | `"unsigned"` |
| `:value_length` | The number of bits to use for this parameter | True | |
| `:endianness` | The endianness to be used to interpret the parameter | False | `"little"` |
| `:unit` | An informational unit related to the parameter's value | False | |
| `:scale` | A decimal scale to be applied on the raw value, defined as a string in YAML | False | "1" |
| `:offset` | A decimal offset to be applied on the raw value, defined as a string in YAML  | False | "0" |

##### Example

```YAML
---
can_networks:
  my_network:
    bitrate: 500000
    obd2_requests:
      - name: obd2_request1
        request_frame_id: 0x7DF
        response_frame_id: 0x7E8
        frequency: 20
        mode: 0x01
        parameters:
          - name: speed
            id: 0x0D
            value_length: 8
          - name: rotation_per_minute
            id: 0x0C
            value_length: 16
            scale: "0.25"
```

#### Utilities

In order to keep your YAML file maintainable, Cantastic allows you to split it in multiple files and to import them using the following syntax:

`import!:ovcs_mini/generic_controller/0x701_main_controller_alive.yml`

Paths are resolved relative to the importing YAML's directory. To import from another OTP application's `priv/` directory (useful when frame definitions live in a shared library), prefix the path with `@<otp_app>:`:

`import!:@ovcs_can:can/components/ovcs/0x1A0_vms_status.yml`

The path after `@otp_app:` is resolved against `:code.priv_dir(:otp_app)`.

##### Example:

```YAML
#  my_vehicle.yml
---
can_networks:
  ovcs:
    bitrate: 500000
    emitted_frames:
      - import!:./frames/frame1.yml
      - ...
    received_frames:
      - import!:./frames/frame2.yml
      - ...
    obd2_requests:
      - import!:./obd2_requests/frame2.yml
      - ....
```

```YAML
#  frames/frame1.yml
---
name: frame1
id: 0x100
frequency: 20
signals:
  - name: counter
    kind: integer
    value_start: 0
    value_length: 8
```

## OBD2 / KWP2000 / UDS diagnostics

On top of plain CAN, Cantastic ships brand-agnostic codecs for the standard
diagnostic protocols you'll meet on any modern vehicle: SAE J1979 (OBD2),
ISO 14230-3 (KWP2000) and ISO 14229-1 (UDS). Diagnostic requests are declared
in the same YAML used for CAN frames (see the
[OBD2 request definitions](#obd2-request-definitions) section above) and
subscribed to from your application code; responses arrive as messages.

### Supported services

| Mode | Service  | Standard | Purpose |
|------|----------|----------|---------|
| 0x01 | `Mode01` | OBD2 | Show current data (live PIDs) |
| 0x02 | `Mode02` | OBD2 | Show freeze frame data |
| 0x03 | `Mode03` | OBD2 | Read stored DTCs |
| 0x04 | `Mode04` | OBD2 | Clear emission DTCs |
| 0x07 | `Mode07` | OBD2 | Read pending DTCs |
| 0x09 | `Mode09` | OBD2 | Read vehicle information (VIN, calibration IDs) |
| 0x0A | `Mode0A` | OBD2 | Read permanent DTCs |
| 0x10 | `Mode10` | UDS | DiagnosticSessionControl |
| 0x11 | `Mode11` | UDS | ECUReset |
| 0x14 | `Mode14` | UDS | ClearDiagnosticInformation |
| 0x19 | `Mode19` | UDS | ReadDTCInformation (with status bytes) |
| 0x1A | `Mode1A` | KWP2000 | ReadECUIdentification (Toyota/Lexus VIN read) |
| 0x21 | `Mode21` | KWP2000 | ReadDataByLocalIdentifier (Toyota live data) |
| 0x22 | `Mode22` | UDS | ReadDataByIdentifier (16-bit DIDs) |
| 0x2E | `Mode2E` | UDS | WriteDataByIdentifier |
| 0x31 | `Mode31` | UDS | RoutineControl (start / stop / get result) |
| 0x3E | `Mode3E` | UDS | TesterPresent (session keepalive) |

Negative responses (`0x7F SID NRC`) reach subscribers as
`{:handle_obd2_error, {:nrc, sid, code, name}}` and the request process
stays alive — no crashes when an ECU rejects a request.

### Brand-specific use cases

Manufacturers expose hundreds of proprietary DIDs, routines and local
identifiers behind the standard services. Cantastic stays brand-agnostic:
whenever a payload is brand-specific (Nissan Leaf cell voltages behind
Mode 0x22, VW long-coding bytes behind Mode 0x2E, Toyota engine maps behind
Mode 0x21, etc.) declare the parameter as `kind: "bytes"` and decode the
raw payload inside your own response handler. No brand quirks need to land
in the library itself.

### Further reading

For the per-mode YAML reference, the supported parameter kinds, the
brand-specific extension pattern in detail and concrete real-world workflows
(e.g. clearing a stubborn DTC on a modern UDS-only ECU; reading live data on
a Toyota family vehicle), see the
[`Cantastic.OBD2`](https://hexdocs.pm/cantastic/Cantastic.OBD2.html)
module documentation.

## Real world example

Cantastic powers the [Open Vehicle Control System](https://github.com/open-vehicle-control-system/ovcs).
Concrete usage:

* CAN topology YAMLs: `vehicles/ovcs1/priv/can/vms.yml` (which `import!`s
  shared component specs from `libraries/ovcs_can/priv/can/components/`).
* An emitter / receiver / frame reception handler:
  `vms/core/lib/vms_core/components/nissan/leaf_aze0/inverter.ex`.
* OBD2 request definitions: `vehicles/obd2/priv/can/vms.yml`.
