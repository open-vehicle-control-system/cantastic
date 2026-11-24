defmodule Cantastic.Supervisor do
  @moduledoc """
  The root of Cantastic's supervision tree.

  `Cantastic.Application` starts it by default. To decide yourself when the CAN
  interfaces are brought up - for instance only once the adapter is present -
  set `runtime: false` on the dependency and add this module to your own
  supervision tree:

      children = [
        {Cantastic.Supervisor, max_restarts: 0}
      ]

  Only one instance may run at a time, since its processes are registered under
  fixed names.

  ## Options

    * `:max_restarts` and `:max_seconds` - the restart intensity of this
      supervisor and of the dynamic supervisor that runs the receivers,
      emitters and watchers. Defaults to OTP's 3 restarts in 5 seconds. With
      `max_restarts: 0`, any crash - such as a receiver losing its socket when
      a USB adapter is unplugged - stops the whole tree instead of restarting a
      process on a socket that is no longer usable, so the failure reaches your
      own supervisor.
  """

  use Supervisor

  @doc false
  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    restart_intensity = Keyword.take(opts, [:max_restarts, :max_seconds])

    children = [
      {Cantastic.ConfigurationStore, []},
      {DynamicSupervisor,
       [name: Cantastic.DynamicSupervisor, strategy: :one_for_one] ++ restart_intensity},
      {Cantastic.Socketcand, []},
      {Cantastic.DynamicInitializer, []}
    ]

    Supervisor.init(children, [strategy: :one_for_one] ++ restart_intensity)
  end
end
