# Shared by the tools/e2e scripts: a throwaway database with two boards in
# the user's vault (/Keystone and /Journal Desk), a folder Specs with a
# note "Acme call" in it, a server of its own, and a sign-in link. Source it,
# then call e2e_start; it sets KB HUNT SPECS PAGE LINK BASE, and the server
# and database go when the script exits. Seed with e2e_seed, below.
#
# E2E_SEED_ONLY=1 runs a script up to its browser: the database, its seeds,
# the server and the sign-in link run as usual, and the script stops at its
# first browser step, failing if a seed did. tools/e2e/check-seeds.sh runs
# every script so.
set -euo pipefail

PORT="${PORT:-4112}"
DB="slipdock_e2e_$$"
LOG="$(mktemp -d)/server.log"
BASE="http://127.0.0.1:$PORT"

export DATABASE_URL="${E2E_DATABASE_URL:-postgres://postgres:postgres@localhost:5434/$DB}"
export SLIPDOCK_BIND_IP=127.0.0.1
export PORT
export SLIPDOCK_AGENTIC_LOGIN=true
export MIX_ENV=dev
# No real mail: the developer's .env names a live relay, and every mention of
# e2e@example.com would go out and bounce. Blank, not unset, so the .env
# cannot fill it back in (config/runtime.exs); mail stays in /dev/mailbox.
export SLIPDOCK_SMTP_HOST=""

e2e_start() {
  mix ecto.create --quiet
  mix ecto.migrate --quiet
  mix slipdock.setup --admin e2e@example.com > /dev/null

  local ids
  ids=$(e2e_seed '
    alias Slipdock.{Accounts, Boards, Wiki}
    {:ok, user} = Accounts.get_or_create_user_by_email("e2e@example.com")
    {:ok, kb} = Boards.create_board(%{"name" => "Keystone", "code" => "kbe2e"}, owner_id: user.id)
    {:ok, hunt} = Boards.create_board(%{"name" => "Journal Desk", "code" => "hunte2e"}, owner_id: user.id)
    {:ok, specs} = Wiki.create_folder(kb, %{"name" => "Specs"})
    {:ok, page} = Wiki.create_page(kb, %{"title" => "Acme call", "body" => "Went well.", "folder_id" => specs.id}, user: user)
    IO.puts("IDS #{kb.id} #{hunt.id} #{specs.id} #{page.id}")
  ' | grep '^IDS' | cut -d' ' -f2-)
  read -r KB HUNT SPECS PAGE <<<"$ids"

  mix phx.server > "$LOG" 2>&1 &
  E2E_SERVER=$!
  trap 'kill $E2E_SERVER 2>/dev/null || true; sleep 1; mix ecto.drop --quiet 2>/dev/null || true' EXIT

  for _ in $(seq 1 60); do
    curl -sf -o /dev/null "$BASE/login" && break
    sleep 2
  done

  LINK=$(mix run --no-start -e '
    {:ok, _} = Application.ensure_all_started(:slipdock)
    {:ok, path} = Slipdock.Accounts.write_agentic_login("e2e@example.com", &"'"$BASE"'/login/#{&1}")
    IO.write(File.read!(path))
    File.rm(path)
  ' | tail -1)
}

# e2e_seed CODE runs a script's own seed (Elixir, in single quotes) as the
# app's own -e would, as the system (Slipdock.Policy.as_system/2): no person,
# token or rule is behind a seed, and a write the policy checks
# (Boards.create_board/2 and the rest) is refused when nobody is acting
# (#4308). The e2e owner (e2e@example.com) is put as the actor too, so a
# write that records who made it names them; a step that is someone else's
# puts them as actor itself. Its output is the seed's.
e2e_seed() {
  mix run -e '
    {:ok, e2e_owner} = Slipdock.Accounts.get_or_create_user_by_email("e2e@example.com")
    Slipdock.Actor.put(Slipdock.Actor.web(e2e_owner))
    Slipdock.Policy.as_system("an e2e seed", fn ->
  '"$1"'
    end)
  '
}

# In seed-only mode the script ends, passing, at its first browser step:
# node running a browser script (tools/e2e/*.mjs) says so and exits, since
# whatever comes after checks what the browser did. The fakes (fake-*.mjs)
# and `node -e` still run, since the seeds and the server may need them.
if [[ "${E2E_SEED_ONLY:-}" == 1 ]]; then
  node() {
    case "${1:-}" in
      */fake-*.mjs | fake-*.mjs) command node "$@" ;;
      *.mjs)
        echo "e2e: seeds ran; seed only, so stopping before the browser: $1"
        exit 0
        ;;
      *) command node "$@" ;;
    esac
  }
fi
