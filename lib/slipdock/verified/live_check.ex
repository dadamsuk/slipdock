defmodule Slipdock.Verified.LiveCheck do
  @moduledoc """
  The live check: on a board with `verify_live` on, a verifier of a change
  runs the built app against each real outside service the change calls, and
  gives each as a part of its verdict (`live:<service>=ok|fail|unchecked`,
  see `Slipdock.Verified.Checks`).

  A suite that passes against a stand-in shows the code agrees with the
  stand-in. The builder writes both, so a request the real service refuses
  passes every test. Nothing else a verifier does reaches that: it reads the
  code and runs the same tests.

  The step asks; `given/4` holds the verdict to it. An agent's acceptance
  that says nothing of the live check is refused, so a check that wasn't
  made can't pass for one that was. A service it couldn't reach is
  `unchecked` with why: the acceptance stands, and a finding keeps the gap.

  The keys are the machine's: its local file's `container.verify_env` names
  the variables a verify job gets, and the job's `$SLIPDOCK_LIVE_ENV` names
  the ones that are set.
  """

  alias Slipdock.Boards.{Board, Card}
  alias Slipdock.Verified.{Actors, Checks, Prompts, Util}

  @doc """
  Whether a verifier of `card` makes the live check: `board` asks for it, and
  the card has a change to run (`Prompts.diff_only?/2`: never a spike, a
  `--no-code` completion or an epic with no pull request of its own).
  """
  def asked?(%Card{} = card, %Board{} = board),
    do: board.verify_live == true and Prompts.diff_only?(card, board)

  @doc """
  `:ok`, or the refusal of an agent's acceptance that gives no `live` part on
  a card that asks for one. A person's acceptance is their own look.
  """
  def given("accept", checks, %Card{} = card, actor) do
    if Actors.gated?(actor) and not Checks.live_given?(checks) and asked?(card, Util.board(card)),
      do:
        {:error, :unprocessable_entity,
         "this board asks for a live check: run the built app against each real service the " <>
           "change calls and say what you saw (`--check live:<service>=ok:<what you saw>`), " <>
           "give `live:<service>=unchecked:<why>` for one you couldn't reach, or " <>
           "`live=n/a:<why>` when the change calls none"},
      else: :ok
  end

  def given(_decision, _checks, _card, _actor), do: :ok

  @doc "The step in a verify or audit prompt, as a list: empty when it isn't asked for."
  def steps(%Card{} = card, %Board{} = board),
    do: if(asked?(card, board), do: [step()], else: [])

  @doc "The part as the prompt's list of parts names it, or \"\"."
  def part(%Card{} = card, %Board{} = board) do
    if asked?(card, board),
      do: ", `live:<service>=ok|fail|unchecked:<what you saw, or why not>`, `live=n/a:<why>`",
      else: ""
  end

  @doc "The live check's step."
  def step do
    """
    The live check: does the running app work with the real services? A test with a fake, a mock or a local stand-in shows the code agrees with the stand-in, which the builder wrote too. It can't show that the real service takes the request.
       - List each outside service whose calls the change adds or alters (a model API, a payment, mail or storage service, another team's API): read the diff for HTTP clients, SDKs, base URLs and keys, and the tests for fakes, mocks and stand-ins, each of which marks one. The app's own database, run beside it, isn't one. None: `--check live=n/a:"why"`.
       - For each, build and start the app from the clean tree as a user would, with the service's real address: no fake, no stand-in, no base URL pointing at one, and a network. Drive the changed feature through the app's own screen or API with a realistic input (the repository's samples), so the app builds the request. A call you write yourself proves nothing about the app's.
       - The keys you may use are the variables named in `$SLIPDOCK_LIVE_ENV`; use no other key you find. Pass one on by name (`docker run -e NAME`), and never print, log or report its value. Make the fewest calls that show it works, and none that spends real money, writes to anyone or changes data that isn't a test's.
       - Judge what came back, not that something did: the result is right for the input. An error the app handles neatly is still a failure of the feature.
       - Worked: `--check live:<service>=ok:"what you did and saw"`.
       - The service refused the app's request, or the feature gave a wrong result: a rejection, with the service's own words: `--check live:<service>=fail:"400: <its message>"`. An outage, a rate limit or a refused key is not the app's fault: try once more, then it is unchecked.
       - You couldn't reach it (no key, no network): `--check live:<service>=unchecked:"why"`. Never give `ok` from reading the code or from a stand-in. It doesn't reject the card: it is kept as a finding, so a person knows.
       A bar item or a rule that keeps the tests offline is about the tests, and doesn't excuse this check. An acceptance with no `live` part is refused. Step: `checking the running app`\
    """
  end
end
