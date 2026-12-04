defmodule Cantastic.Frame do
  @moduledoc """
    `Cantastic.Frame` is a `Struct` used to represent one CAN frame.

    You will receive this `Struct` fom `Cantastic.Receiver` each time a frame is received on the CAN network.

    The attributes are the following:

    * `:id` The frame id (`Integer`): 11 bits, or 29 bits when `:extended` is true.
    * `:extended` Whether the frame uses the 29-bit identifier format (CAN 2.0B).
    * `:remote_transmission_request` Whether the frame is a remote transmission
      request, asking the node that owns the id to send the matching data frame.
      A remote transmission request carries no data of its own.
    * `:name` The frame name.
    * `:byte_number` The number of data bytes in this frame.
    * `:raw_data` The raw bytes received on the CAN network.
    * `:network_name` The name of the CAN network as defined in your YAML file.
    * `:created_at` The `DateTime` at which the   `Struct` has been created in OTP.
    * `:reception_timestamp`  The `DateTime` at which the frame was received by the kernel.
    * `:signals` A `Map` of the signals contained in this frame.
  """

  alias Cantastic.{Util, Signal, FrameSpecification}
  alias Decimal, as: D

  defstruct [
    :id,
    :name,
    :byte_number,
    :raw_data,
    :network_name,
    :created_at,
    :reception_timestamp,
    extended: false,
    remote_transmission_request: false,
    signals: %{}
  ]

  @doc false
  def build_raw(frame_specification, parameters) do
    {:ok, raw_data} = build_raw_data(frame_specification, parameters)

    frame = %__MODULE__{
      id: frame_specification.id,
      extended: frame_specification.extended,
      remote_transmission_request: frame_specification.remote_transmission_request,
      network_name: frame_specification.network_name,
      raw_data: raw_data,
      byte_number: frame_specification.byte_number,
      created_at: DateTime.utc_now()
    }

    {:ok, to_raw(frame)}
  end

  @doc false
  defp build_raw_data(frame_specification, parameters) do
    raw_data =
      frame_specification.signal_specifications
      |> Enum.reduce(<<>>, fn signal_specification, raw_data ->
        value = (parameters || %{})[signal_specification.name]
        raw_signal = Signal.build_raw(signal_specification, value)

        if is_nil(raw_signal),
          do:
            throw(
              "Signal '#{frame_specification.network_name}.#{frame_specification.name}.#{signal_specification.name}' value is missing from emitter data."
            )

        <<raw_data::bitstring, raw_signal::bitstring>>
      end)
      |> include_checksum_if_required(frame_specification, parameters)

    {:ok, raw_data}
  end

  @doc false
  defp include_checksum_if_required(raw_data, %FrameSpecification{checksum_required: false}, _),
    do: raw_data

  defp include_checksum_if_required(raw_data, frame_specification, parameters) do
    checksum = parameters[frame_specification.checksum_signal_specification.name].(raw_data)
    checksum_specification = frame_specification.checksum_signal_specification
    raw_checksum = Signal.build_raw_decimal(checksum_specification, D.new(checksum))
    head_length = checksum_specification.value_start
    <<head::bitstring-size(^head_length), tail::bitstring>> = raw_data
    <<head::bitstring, raw_checksum::bitstring, tail::bitstring>>
  end

  @doc false
  def interpret(frame, frame_specification) do
    signals =
      frame_specification.signal_specifications
      |> Enum.reduce(%{}, fn signal_specification, acc ->
        {:ok, signal} = Signal.interpret(frame, signal_specification)
        put_in(acc, [signal.name], signal)
      end)

    frame = %{frame | name: frame_specification.name, signals: signals}
    {:ok, frame}
  rescue
    # A signal is pattern-matched out of the raw data by bit offset, so a
    # frame shorter than the specification expects -- a truncated DLC, bus
    # noise, a foreign device sharing an id -- raises here. That is one bad
    # frame, not a reason to crash the network's receiver; report it so the
    # caller can skip and log it.
    error -> {:error, error}
  end

  @doc """
  Returns a `String` representation of the frame, used for debugging.

  ## Example

      iex> Cantastic.Frame.to_string(frame)
      "[Frame] my_network - 0x7A1 3 00 AA BB"

  """
  def to_string(frame) do
    "[Frame] #{frame.network_name} - #{format_id(frame)}  [#{frame.byte_number}]  #{format_data(frame)}"
  end

  @doc false
  def format_id(%{extended: true} = frame) do
    frame.id
    |> Integer.to_string(16)
    |> String.pad_leading(8, "0")
    |> Kernel.<>(" (ext)")
    |> format_remote_transmission_request(frame)
  end

  def format_id(frame) do
    frame.id |> Util.integer_to_hex() |> format_remote_transmission_request(frame)
  end

  defp format_remote_transmission_request(formatted, %{remote_transmission_request: true}),
    do: formatted <> " (remote request)"

  defp format_remote_transmission_request(formatted, _frame), do: formatted

  @doc false
  def format_data(frame) do
    frame.raw_data
    |> Util.bin_to_hex()
    |> String.split("", trim: true)
    |> Enum.chunk_every(2)
    |> Enum.join(" ")
  end

  @doc false
  def to_raw(frame) do
    byte_number = frame.byte_number
    padding = 8 - byte_number

    # struct can_frame: a 32-bit can_id (identifier plus flags, CAN_EFF_FLAG
    # for an extended frame and CAN_RTR_FLAG for a remote request), the data
    # length, three bytes of padding, and eight data bytes. A remote request
    # declares no signals, so its data length is zero and the data bytes are
    # all padding.
    <<FrameSpecification.can_id(frame)::little-integer-size(32), byte_number, 0::3*8>> <>
      frame.raw_data <>
      <<0::padding*8>>
  end
end
