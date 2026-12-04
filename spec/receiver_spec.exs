defmodule Cantastic.ReceiverSpec do
  use ESpec

  alias Cantastic.{
    Receiver,
    Frame,
    FrameSpecification,
    SignalSpecification,
    SocketMessage,
    FakeSocket
  }

  alias Decimal, as: D

  @receiver_process_name :CantasticTestNetworkReceiver

  defp socketcan_frame(id, data) do
    byte_number = byte_size(data)
    padding = 8 - byte_number

    <<
      id::little-integer-size(32),
      byte_number::little-integer-size(8),
      0::24,
      data::binary,
      0::padding*8
    >>
  end

  defp voltage_signal_spec do
    %SignalSpecification{
      name: "voltage",
      network_name: :test_network,
      frame_id: 0x100,
      frame_name: "battery_status",
      kind: "integer",
      precision: 2,
      sign: "unsigned",
      endianness: "little",
      value_start: 0,
      value_length: 16,
      scale: D.new(1),
      offset: D.new(0)
    }
  end

  defp battery_status_frame_spec do
    %FrameSpecification{
      id: 0x100,
      name: "battery_status",
      network_name: :test_network,
      signal_specifications: [voltage_signal_spec()],
      frame_handlers: [],
      data_length: 16,
      byte_number: 2,
      checksum_required: false
    }
  end

  defp battery_status_request_frame_spec do
    %FrameSpecification{
      id: 0x100,
      remote_transmission_request: true,
      name: "battery_status_request",
      network_name: :test_network,
      signal_specifications: [],
      frame_handlers: [],
      data_length: 0,
      byte_number: 0,
      checksum_required: false
    }
  end

  defp vesc_status_frame_spec do
    %FrameSpecification{
      id: 0x903,
      extended: true,
      name: "vesc_status",
      network_name: :test_network,
      signal_specifications: [
        %SignalSpecification{
          name: "erpm",
          network_name: :test_network,
          frame_id: 0x903,
          frame_name: "vesc_status",
          kind: "integer",
          precision: 0,
          sign: "signed",
          endianness: "big",
          value_start: 0,
          value_length: 32,
          scale: D.new(1),
          offset: D.new(0)
        }
      ],
      frame_handlers: [],
      data_length: 32,
      byte_number: 4,
      checksum_required: false
    }
  end

  describe "receiving an extended frame" do
    before do
      allow(Cantastic.Socket)
      |> to(
        accept(:receive_message, fn _socket ->
          raw = FakeSocket.pop_recv()
          {:ok, %SocketMessage{raw: raw, reception_timestamp: 0}}
        end)
      )

      {:ok, pid} =
        Receiver.start_link(%{
          process_name: @receiver_process_name,
          frame_specifications: %{
            0x100 => battery_status_frame_spec(),
            0x80000903 => vesc_status_frame_spec()
          },
          socket: :fake_socket,
          network_name: :test_network
        })

      {:shared, receiver_pid: pid}
    end

    finally do
      pid = shared.receiver_pid

      if Process.alive?(pid) do
        Process.unlink(pid)
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        after
          500 -> :ok
        end
      end
    end

    it "delivers it decoded, flagged as extended" do
      :ok = Receiver.subscribe(self(), :test_network, "vesc_status")
      # can_id with CAN_EFF_FLAG set, then 10000 ERPM big-endian.
      FakeSocket.push_recv(socketcan_frame(0x80000903, <<0x00, 0x00, 0x27, 0x10>>))

      assert_receive {:handle_frame,
                      %Frame{name: "vesc_status", extended: true, signals: signals}},
                     1_000

      expect(signals["erpm"].value) |> to(eq(10_000))
    end

    it "does not confuse a standard frame carrying the same numeric id with it" do
      :ok = Receiver.subscribe(self(), :test_network, "vesc_status")
      FakeSocket.push_recv(socketcan_frame(0x903, <<0x00, 0x00, 0x27, 0x10>>))

      refute_receive {:handle_frame, _}, 200
    end
  end

  describe "receiving a remote request" do
    before do
      allow(Cantastic.Socket)
      |> to(
        accept(:receive_message, fn _socket ->
          raw = FakeSocket.pop_recv()
          {:ok, %SocketMessage{raw: raw, reception_timestamp: 0}}
        end)
      )

      {:ok, pid} =
        Receiver.start_link(%{
          process_name: @receiver_process_name,
          frame_specifications: %{
            0x100 => battery_status_frame_spec(),
            0x40000100 => battery_status_request_frame_spec()
          },
          socket: :fake_socket,
          network_name: :test_network
        })

      {:shared, receiver_pid: pid}
    end

    finally do
      pid = shared.receiver_pid

      if Process.alive?(pid) do
        Process.unlink(pid)
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        after
          500 -> :ok
        end
      end
    end

    it "delivers it flagged as a remote request, carrying no data" do
      :ok = Receiver.subscribe(self(), :test_network, "battery_status_request")
      # CAN_RTR_FLAG set, asking for the two bytes battery_status carries.
      FakeSocket.push_recv(socketcan_frame(0x40000100, <<0x00, 0x00>>))

      assert_receive {:handle_frame, %Frame{name: "battery_status_request"} = frame}, 1_000

      expect(frame.remote_transmission_request) |> to(eq(true))
      expect(frame.raw_data) |> to(eq(<<>>))
    end

    it "does not deliver it as the data frame sharing its id" do
      :ok = Receiver.subscribe(self(), :test_network, "battery_status")
      FakeSocket.push_recv(socketcan_frame(0x40000100, <<0x00, 0x00>>))

      refute_receive {:handle_frame, %Frame{name: "battery_status"}}, 200
    end
  end

  describe "subscribing to a frame" do
    before do
      allow(Cantastic.Socket)
      |> to(
        accept(:receive_message, fn _socket ->
          raw = FakeSocket.pop_recv()
          {:ok, %SocketMessage{raw: raw, reception_timestamp: 0}}
        end)
      )

      {:ok, pid} =
        Receiver.start_link(%{
          process_name: @receiver_process_name,
          frame_specifications: %{0x100 => battery_status_frame_spec()},
          socket: :fake_socket,
          network_name: :test_network
        })

      {:shared, receiver_pid: pid}
    end

    finally do
      pid = shared.receiver_pid

      if Process.alive?(pid) do
        Process.unlink(pid)
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        after
          500 -> :ok
        end
      end
    end

    context "when a known frame arrives on the bus" do
      it "delivers a :handle_frame message with the decoded signal values" do
        :ok = Receiver.subscribe(self(), :test_network, "battery_status")
        FakeSocket.push_recv(socketcan_frame(0x100, <<0x32, 0x00>>))

        assert_receive {:handle_frame, %Frame{name: "battery_status", signals: signals}}, 1_000
        expect(signals["voltage"].value) |> to(eq(50))
      end
    end

    context "when a frame arrives whose id is not in the spec map" do
      it "does not deliver any message to the subscriber" do
        :ok = Receiver.subscribe(self(), :test_network, "battery_status")
        FakeSocket.push_recv(socketcan_frame(0x999, <<0x00, 0x00>>))

        refute_receive {:handle_frame, _}, 200
      end
    end

    context "when no subscriber is registered for the arriving frame" do
      it "decodes silently without sending any message" do
        FakeSocket.push_recv(socketcan_frame(0x100, <<0x32, 0x00>>))
        refute_receive {:handle_frame, _}, 200
      end
    end

    context "when subscribing to a frame the network does not declare" do
      it "returns an error to the caller and keeps the receiver alive" do
        expect(Receiver.subscribe(self(), :test_network, "not_a_frame"))
        |> to(eq({:error, "Frame(s) 'not_a_frame' not found for network 'test_network'"}))

        Process.sleep(50)
        expect(Process.alive?(shared.receiver_pid)) |> to(be_true())

        :ok = Receiver.subscribe(self(), :test_network, "battery_status")
        FakeSocket.push_recv(socketcan_frame(0x100, <<0x32, 0x00>>))
        assert_receive {:handle_frame, %Frame{name: "battery_status"}}, 1_000
      end

      it "subscribes to none of the listed frames when one of them is undeclared" do
        expect(Receiver.subscribe(self(), :test_network, ["battery_status", "not_a_frame"]))
        |> to(eq({:error, "Frame(s) 'not_a_frame' not found for network 'test_network'"}))

        FakeSocket.push_recv(socketcan_frame(0x100, <<0x32, 0x00>>))
        refute_receive {:handle_frame, _}, 200
        expect(Process.alive?(shared.receiver_pid)) |> to(be_true())
      end
    end

    context "when a frame is listed twice" do
      it "subscribes once" do
        :ok = Receiver.subscribe(self(), :test_network, ["battery_status", "battery_status"])
        FakeSocket.push_recv(socketcan_frame(0x100, <<0x32, 0x00>>))

        assert_receive {:handle_frame, %Frame{name: "battery_status"}}, 1_000
        refute_receive {:handle_frame, _}, 200
      end
    end

    context "when several frames arrive in succession" do
      it "delivers a :handle_frame message for each of them in order" do
        :ok = Receiver.subscribe(self(), :test_network, "battery_status")
        FakeSocket.push_recv(socketcan_frame(0x100, <<0x0A, 0x00>>))
        FakeSocket.push_recv(socketcan_frame(0x100, <<0x14, 0x00>>))
        FakeSocket.push_recv(socketcan_frame(0x100, <<0x1E, 0x00>>))

        assert_receive {:handle_frame, %Frame{signals: %{"voltage" => %{value: 10}}}}, 1_000
        assert_receive {:handle_frame, %Frame{signals: %{"voltage" => %{value: 20}}}}, 1_000
        assert_receive {:handle_frame, %Frame{signals: %{"voltage" => %{value: 30}}}}, 1_000
      end
    end

    context "when frames are queued faster than one per millisecond" do
      it "delivers 2000 queued frames within 1.5 seconds" do
        :ok = Receiver.subscribe(self(), :test_network, "battery_status")
        Enum.each(1..2_000, fn _ -> FakeSocket.push_recv(socketcan_frame(0x100, <<0x32, 0x00>>)) end)
        deadline = System.monotonic_time(:millisecond) + 1_500

        Enum.each(1..2_000, fn _ ->
          remaining = max(deadline - System.monotonic_time(:millisecond), 0)
          assert_receive {:handle_frame, %Frame{}}, remaining
        end)
      end
    end
  end
end
