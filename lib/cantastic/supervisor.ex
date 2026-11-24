defmodule Cantastic.Supervisor do
  @moduledoc """
  The root of Cantastic's supervision tree.

  `Cantastic.Application` starts it by default. To decide yourself when the CAN
  interfaces are brought up - for instance only once the adapter is present -
  set `runtime: false` on the dependency and add this module to your own
  supervision tree:

      children = [
        Cantastic.Supervisor
      ]

  Only one instance may run at a time, since its processes are registered under
  fixed names.
  """

  use Supervisor

  @doc false
  def start_link(init_arg \\ []) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      {Cantastic.ConfigurationStore, []},
      {DynamicSupervisor, name: Cantastic.DynamicSupervisor, strategy: :one_for_one},
      {Cantastic.Socketcand, []},
      {Cantastic.DynamicInitializer, []}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
