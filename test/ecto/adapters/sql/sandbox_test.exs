defmodule Ecto.Adapters.SQL.SandboxTest do
  use ExUnit.Case, async: true

  alias Ecto.Adapters.SQL.Sandbox.Connection

  # Replies with the next result in the process dictionary, :ok by default,
  # and sends the callback and the mode it was given to the test process.
  defmodule Driver do
    def handle_begin(opts, state), do: reply(:begin, opts, state)
    def handle_commit(opts, state), do: reply(:commit, opts, state)
    def handle_rollback(opts, state), do: reply(:rollback, opts, state)

    def handle_execute(query, _params, opts, state) do
      send(self(), {:execute, opts[:mode]})
      {:ok, query, :result, state}
    end

    defp reply(callback, opts, state) do
      send(self(), {callback, opts[:mode]})

      case Process.delete(:reply) do
        nil -> {:ok, :result, state}
        status -> {status, state}
      end
    end
  end

  @idle {Driver, :state, 0}
  @savepoint [mode: :savepoint]

  defp ok!({:ok, _result, state}), do: state

  defp begin!(state, opts \\ []), do: ok!(Connection.handle_begin(opts, state))
  defp commit!(state, opts \\ []), do: ok!(Connection.handle_commit(opts, state))
  defp rollback!(state, opts \\ []), do: ok!(Connection.handle_rollback(opts, state))

  defp query_mode(state) do
    {:ok, _, _, ^state} = Connection.handle_execute(:query, [], [], state)
    assert_received {:execute, mode}
    mode
  end

  test "runs transactions as savepoints" do
    state = begin!(@idle)
    assert_received {:begin, :savepoint}
    assert commit!(state) == @idle
    assert_received {:commit, :savepoint}

    assert @idle |> begin!() |> rollback!() == @idle
    assert_received {:rollback, :savepoint}
  end

  test "nests savepoints to any depth" do
    one = begin!(@idle)
    two = begin!(one, @savepoint)
    three = begin!(two, @savepoint)

    assert rollback!(three, @savepoint) == two
    assert commit!(three, @savepoint) == two
    assert commit!(two, @savepoint) == one
    assert commit!(one) == @idle
  end

  test "allows a plain transaction after an outermost savepoint transaction" do
    for conclude <- [&commit!/2, &rollback!/2] do
      state = @idle |> begin!(@savepoint) |> conclude.(@savepoint)
      assert state == @idle
      assert state |> begin!() |> commit!() == @idle
    end
  end

  test "wraps queries in a savepoint only outside of transactions" do
    one = begin!(@idle)
    two = begin!(one, @savepoint)

    assert query_mode(@idle) == :savepoint
    assert query_mode(two) == nil
    assert query_mode(rollback!(two, @savepoint)) == nil
    assert query_mode(commit!(one)) == :savepoint
  end

  test "keeps the outer transaction when a savepoint fails to begin" do
    one = begin!(@idle)
    Process.put(:reply, :error)
    assert Connection.handle_begin(@savepoint, one) == {:error, one}
  end

  test "keeps the outer transaction when rolling back after a failed commit" do
    one = begin!(@idle)
    two = begin!(one, @savepoint)

    Process.put(:reply, :error)
    assert {:error, state} = Connection.handle_commit(@savepoint, two)
    assert rollback!(state, @savepoint) == one
  end

  test "raises on nested begin without savepoint mode" do
    assert_raise ArgumentError, ~r/without mode: :savepoint/, fn ->
      Connection.handle_begin([], begin!(@idle))
    end
  end
end
