defmodule Cantastic.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    Cantastic.Supervisor.start_link()
  end
end
