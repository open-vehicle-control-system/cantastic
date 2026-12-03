defmodule Cantastic.Signal do
  @moduledoc """
    `Cantastic.Signal` is a `Struct` used to represent one CAN frame signal.

    Each received `Cantastic.Frame` contains a list of `:signals`

    The attributes are the following:

    * `:name` The signal's name, as defined in your YAML file.
    * `:frame_name` The signal's frame name.
    * `:value` The interpreted value based on the rules defined in you YAML file.
    * `:raw_value` The raw value received on the CAN network.
    * `:unit` The unit defined in your YAML file (`String`).
    * `:kind` The kind defined in your YAML file, one off:
      * `:static`
      * `:integer`
      * `:decimal`
      * `:float`
      * `:enum`

    A `:float` signal's value is a native float, or one of the atoms `:nan`,
    `:infinity` and `:negative_infinity` for the IEEE-754 encodings the BEAM has
    no float term for. Those atoms are accepted when emitting a frame too.
  """

  import Bitwise

  alias Decimal, as: D

  defstruct [
    :name,
    :frame_name,
    :value,
    :raw_value,
    :unit,
    :kind
  ]

  @doc """
  Returns a `String` representation of the signal, used for debugging.

  ## Example

      iex> Cantastic.Signal.to_string(signal)
      "[Signal] my_frame_name.signal_name = 12"

  """
  def to_string(signal) do
    "[Signal] #{signal.frame_name}.#{signal.name} = #{signal.value}"
  end

  @doc false
  def build_raw(signal_specification, value) do
    case signal_specification.kind do
      "static" ->
        signal_specification.value

      "integer" ->
        build_raw_decimal(signal_specification, D.new(value))

      "decimal" ->
        build_raw_decimal(signal_specification, value)

      "float" ->
        build_raw_float(signal_specification, value)

      "enum" ->
        signal_specification.reverse_mapping[value]

      "checksum" ->
        <<>>
    end
  end

  @doc false
  def build_raw_decimal(signal_specification, value) do
    offsetted = value |> D.sub(signal_specification.offset)
    scaled = offsetted |> D.div(signal_specification.scale)
    int = scaled |> D.round() |> D.to_integer()

    case {signal_specification.endianness, signal_specification.sign} do
      {"little", "signed"} ->
        <<int::little-signed-integer-size(signal_specification.value_length)>>

      {"little", "unsigned"} ->
        <<int::little-unsigned-integer-size(signal_specification.value_length)>>

      {"big", "signed"} ->
        <<int::big-signed-integer-size(signal_specification.value_length)>>

      {"big", "unsigned"} ->
        <<int::big-unsigned-integer-size(signal_specification.value_length)>>
    end
  end

  @doc false
  def interpret(frame, signal_specification) do
    signal = %__MODULE__{
      name: signal_specification.name,
      frame_name: signal_specification.frame_name,
      kind: signal_specification.kind,
      unit: signal_specification.unit,
      value: nil
    }

    {:ok, raw_value, value_length} = extract_raw_value(frame.raw_data, signal_specification)

    try do
      value =
        case signal_specification.kind do
          "static" ->
            raw_value

          "decimal" ->
            interpret_decimal(raw_value, signal_specification, value_length)
            |> D.round(signal_specification.precision)

          "float" ->
            interpret_float(raw_value, signal_specification, value_length)

          kind when kind in ["integer", "checksum"] ->
            interpret_decimal(raw_value, signal_specification, value_length)
            |> D.round()
            |> D.to_integer()

          "enum" ->
            signal_specification.mapping[raw_value]
        end

      {:ok, %{signal | value: value, raw_value: raw_value}}
    rescue
      error in MatchError ->
        {:error, error}
    end
  end

  @doc false
  defp build_raw_float(signal_specification, value)
       when value in [:nan, :infinity, :negative_infinity] do
    signal_specification.value_length
    |> non_finite_bits(value)
    |> reorder_bytes(signal_specification.endianness, signal_specification.value_length)
  end

  # `scale` and `offset` default to 1 and 0, which makes this the identity for
  # the usual case of a raw IEEE-754 value on the wire.
  defp build_raw_float(signal_specification, value) do
    scaled =
      (value - D.to_float(signal_specification.offset)) / D.to_float(signal_specification.scale)

    case signal_specification.endianness do
      "little" -> <<scaled::little-float-size(signal_specification.value_length)>>
      "big" -> <<scaled::big-float-size(signal_specification.value_length)>>
    end
  end

  @doc false
  defp interpret_decimal(raw_val, signal_specification, value_length) do
    int =
      case {signal_specification.endianness, signal_specification.sign} do
        {"little", "signed"} ->
          <<val::little-signed-integer-size(^value_length)>> = raw_val
          val

        {"little", "unsigned"} ->
          <<val::little-unsigned-integer-size(^value_length)>> = raw_val
          val

        {"big", "signed"} ->
          <<val::big-signed-integer-size(^value_length)>> = raw_val
          val

        {"big", "unsigned"} ->
          <<val::big-unsigned-integer-size(^value_length)>> = raw_val
          val
      end

    D.new(int) |> D.mult(signal_specification.scale) |> D.add(signal_specification.offset)
  end

  @doc false
  defp interpret_float(raw_val, signal_specification, value_length) do
    canonical = reorder_bytes(raw_val, signal_specification.endianness, value_length)

    case non_finite_value(canonical, value_length) do
      nil -> finite_float_value(raw_val, signal_specification, value_length)
      non_finite -> non_finite
    end
  end

  @doc false
  defp finite_float_value(raw_val, signal_specification, value_length) do
    float =
      case signal_specification.endianness do
        "little" ->
          <<val::little-float-size(^value_length)>> = raw_val
          val

        "big" ->
          <<val::big-float-size(^value_length)>> = raw_val
          val
      end

    float * D.to_float(signal_specification.scale) + D.to_float(signal_specification.offset)
  end

  # The BEAM has no NaN or infinity float term, so the non-finite encodings are
  # carried as atoms and assembled from their IEEE-754 fields instead. A quiet
  # NaN is the one with the leading mantissa bit set.
  @doc false
  defp non_finite_bits(value_length, value) do
    exponent_length = exponent_length(value_length)
    mantissa_length = value_length - exponent_length - 1
    exponent = (1 <<< exponent_length) - 1

    case value do
      :nan -> <<0::1, exponent::size(exponent_length), 1::1, 0::size(mantissa_length - 1)>>
      :infinity -> <<0::1, exponent::size(exponent_length), 0::size(mantissa_length)>>
      :negative_infinity -> <<1::1, exponent::size(exponent_length), 0::size(mantissa_length)>>
    end
  end

  @doc false
  defp non_finite_value(canonical, value_length) do
    exponent_length = exponent_length(value_length)
    mantissa_length = value_length - exponent_length - 1

    <<sign::1, exponent::size(^exponent_length), mantissa::size(^mantissa_length)>> = canonical

    non_finite_value(sign, exponent, mantissa, (1 <<< exponent_length) - 1)
  end

  defp non_finite_value(_sign, exponent, _mantissa, max_exponent) when exponent != max_exponent,
    do: nil

  defp non_finite_value(_sign, _exponent, mantissa, _max_exponent) when mantissa != 0, do: :nan
  defp non_finite_value(1, _exponent, _mantissa, _max_exponent), do: :negative_infinity
  defp non_finite_value(0, _exponent, _mantissa, _max_exponent), do: :infinity

  @doc false
  defp exponent_length(16), do: 5
  defp exponent_length(32), do: 8
  defp exponent_length(64), do: 11

  # Reversing the byte order is its own inverse, so this converts the wire
  # representation to a big-endian one and back again.
  @doc false
  defp reorder_bytes(bits, "big", _value_length), do: bits

  defp reorder_bytes(bits, "little", value_length) do
    <<int::big-unsigned-integer-size(^value_length)>> = bits
    <<int::little-unsigned-integer-size(value_length)>>
  end

  @doc false
  defp extract_raw_value(raw_data, signal_specification) do
    case signal_specification.value_start do
      value_start when is_integer(value_start) ->
        raw_value = extract_segment(raw_data, value_start, signal_specification.value_length)
        {:ok, raw_value, signal_specification.value_length}

      ranges ->
        {raw_value, value_length} =
          ranges
          |> Enum.reduce({<<>>, 0}, fn range, {value_accumulator, value_length_accumulator} ->
            partial_raw_value = extract_segment(raw_data, range.start, range.length)

            {<<partial_raw_value::bitstring, value_accumulator::bitstring>>,
             value_length_accumulator + range.length}
          end)

        {:ok, raw_value, value_length}
    end
  end

  @doc false
  defp extract_segment(raw_data, head_length, value_length) do
    <<_head::bitstring-size(^head_length), segment::bitstring-size(^value_length),
      _tail::bitstring>> = raw_data

    segment
  end
end
