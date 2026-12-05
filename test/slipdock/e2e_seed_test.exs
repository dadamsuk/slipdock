defmodule Slipdock.E2ESeedTest do
  @moduledoc """
  The `tools/e2e` scripts seed through `e2e_seed '…'` (`tools/e2e/lib.sh`),
  which runs the seed as the system (`Slipdock.Policy.as_system/2`): since
  #3168 `Boards.create_board/2` asks the policy, and a seed with nobody
  acting was refused before the browser started (#4308).

  This runs the helper's own Elixir, read from `lib.sh`, around a seed that
  makes a board with only `owner_id:`, and the same seed without it.
  `Slipdock.E2ESeedCallsTest` fails on a bare `mix run -e` in a script.
  """
  use Slipdock.DataCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Actor, Policy}

  @lib "tools/e2e/lib.sh"

  setup do
    owner = user_fixture()
    Policy.forbid_nobody()
    Actor.put(nil)

    seed = """
    attrs = %{"name" => "Seeded", "code" => "#{unique_code()}"}
    {Slipdock.Boards.create_board(attrs, owner_id: #{owner.id}), Slipdock.Policy.system_reason()}
    """

    %{seed: seed}
  end

  test "the helper's wrapper lets a nobody-acting create_board through, as the system",
       %{seed: seed} do
    assert {{:ok, board}, "an e2e seed"} = run(wrapped(seed))
    assert board.name == "Seeded"
  end

  test "the same seed without the wrapper is refused", %{seed: seed} do
    assert {{:error, %Policy.Refused{}}, nil} = run(seed)
  end

  test "lib.sh runs no seed of its own outside e2e_seed" do
    # The helper's own `mix run -e` and the `--no-start` sign-in link.
    runs = Regex.scan(~r/\bmix run\b.*$/m, File.read!(@lib)) |> Enum.map(&hd/1)
    assert length(runs) == 2, Enum.join(runs, "\n")
    assert Enum.count(runs, &(&1 =~ "--no-start")) == 1
  end

  # The seed inside the helper's Elixir: what `e2e_seed` hands `mix run -e`.
  defp wrapped(seed) do
    lib = File.read!(@lib)

    [_, before, after_] =
      Regex.run(~r/^e2e_seed\(\) \{\n  mix run -e '(.*?)'"\$1"'(.*?)'\n\}/ms, lib)

    before <> seed <> after_
  end

  # The value of the code's last expression. The setup leaves the test as a
  # seed starts: no actor, and nobody acting refused.
  defp run(code), do: code |> Code.eval_string() |> elem(0)
end
