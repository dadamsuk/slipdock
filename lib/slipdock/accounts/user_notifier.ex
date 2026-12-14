defmodule Slipdock.Accounts.UserNotifier do
  @moduledoc """
  Every email the server sends to a person: the sign-in link and code,
  signup requests for admins, invitations, the code that confirms a new
  admin address (and the warning to the old one), and support-session
  notices.
  """
  import Swoosh.Email
  require Logger

  alias Slipdock.Mailer

  @doc """
  The sign-in message: a link to click, and the same door as a code to type.

  Both, because neither works everywhere. A link is one click on the machine
  you asked from and useless when the mail arrives on a different one; a code
  survives being read aloud, retyped, or copied out of a terminal.
  """
  def deliver_magic_link(user, url, code \\ nil) do
    minutes = Slipdock.Accounts.UserToken.magic_validity_minutes()
    hi = "Hi#{if user.name, do: " " <> user.name, else: ""},"
    rest = "Either way it works once and expires in #{minutes} minutes."
    ignore = "If you didn't ask for this, you can ignore this email."

    email =
      new()
      |> to({user.name || user.email, user.email})
      |> from(Mailer.from())
      |> subject(subject_for(code))
      |> text_body(magic_text(code, hi, url, rest, ignore))
      |> html_body(
        code_html(code && {"Your Slipdock sign-in code is", code}, [
          hi,
          {:link,
           if(code, do: "Or click this link to sign in:", else: "Click this link to sign in:"),
           url},
          rest,
          ignore
        ])
      )

    # Never log the link or the code: whoever reads the log could sign in as
    # this person. With no mail server, `Slipdock.Accounts` writes them to the
    # sign-in fallback instead, and only while that is switched on.
    with {:ok, _} <- Mailer.deliver_configured(email), do: {:ok, email}
  end

  # The code is the first line, before the greeting: Gmail's "Copy code" chip
  # is a heuristic (no header turns it on), and it finds a code that leads the
  # message with the word "code" beside it, as the subject does (#4775).
  defp magic_text(nil, hi, url, rest, ignore) do
    """
    #{hi}

    Click this link to sign in to Slipdock:

    #{url}

    #{rest}

    #{ignore}
    """
  end

  defp magic_text(code, hi, url, rest, ignore) do
    """
    Your Slipdock sign-in code is #{code}

    #{hi}

    Type the code above, or click this link to sign in to Slipdock:

    #{url}

    #{rest}

    #{ignore}
    """
  end

  defp subject_for(nil), do: "Your Slipdock sign-in link"
  defp subject_for(code), do: "#{code} is your Slipdock sign-in code"

  @doc """
  Tells an admin that somebody is waiting for an account.

  Without this, `approval` mode is a queue nobody looks at — which is why
  choosing that mode without working mail is refused.
  """
  def deliver_signup_request(admin, request) do
    email =
      new()
      |> to({admin.name || admin.email, admin.email})
      |> from(Mailer.from())
      |> subject("#{request.email} would like a Slipdock account")
      |> text_body("""
      #{request.email} has asked for an account on your Slipdock server.
      #{if request.note && request.note != "", do: "\nThey said: #{request.note}\n", else: ""}
      Approve or turn it down under Admin → People.

      #{Slipdock.Automations.Runner.base_url()}/users/signups
      """)

    Logger.info("#{request.email} asked for an account; told #{admin.email}.")

    with {:ok, _} <- Mailer.deliver_configured(email), do: {:ok, email}
  end

  @doc """
  Tells somebody that an account has been made for them, and by whom.

  Before this, an invited account appeared out of nothing: the person had a
  Slipdock login they had never asked for and no way of knowing.
  """
  def deliver_invitation(user, inviter, to, base_url) do
    who = Slipdock.Accounts.User.display_name(inviter)

    email =
      new()
      |> to({user.name || user.email, user.email})
      |> from(Mailer.from())
      |> subject("#{who} has shared something with you on Slipdock")
      |> text_body("""
      #{who} (#{inviter.email}) has given you access to#{if to, do: " " <> to, else: " something"}
      on their Slipdock board.

      That means you now have an account here. Sign in at:

      #{base_url}/login

      Ask for a code with this address — #{user.email} — and you are in.

      If you were not expecting this, you can ignore it: an account nobody
      signs in to does nothing.
      """)

    Logger.info("Invited #{user.email} on behalf of #{inviter.email}.")

    with {:ok, _} <- Mailer.deliver_configured(email), do: {:ok, email}
  end

  @doc "The code that proves a new admin address can actually receive mail."
  def deliver_admin_email_change(address, code, by) do
    who = "#{Slipdock.Accounts.User.display_name(by)} (#{by.email})"

    after_code =
      "Type it under Admin to confirm. Nothing changes until you do: if you were " <>
        "not expecting this, ignore it and nothing will."

    email =
      new()
      |> to(address)
      |> from(Mailer.from())
      |> subject("#{code} confirms you as the Slipdock admin address")
      |> text_body("""
      Your Slipdock confirmation code is #{code}

      #{who} wants this address to be the admin address for their Slipdock server.

      #{after_code}
      """)
      |> html_body(
        code_html({"Your Slipdock confirmation code is", code}, [
          "#{who} wants this address to be the admin address for their Slipdock server.",
          after_code
        ])
      )

    # Not the code: the log is not the inbox this is meant to prove.
    Logger.info("Admin address change to #{address} requested by #{by.email}.")

    with {:ok, _} <- Mailer.deliver_configured(email), do: {:ok, email}
  end

  @doc """
  Warns the address being replaced. Somebody quietly repointing a server at
  their own address should be visible, not silent.
  """
  def deliver_admin_email_warning(old_address, new_address, by) do
    email =
      new()
      |> to(old_address)
      |> from(Mailer.from())
      |> subject("Somebody is changing your Slipdock admin address")
      |> text_body("""
      #{Slipdock.Accounts.User.display_name(by)} (#{by.email}) has asked to change the
      admin address of your Slipdock server from this one to #{new_address}.

      It will not change unless somebody at that address confirms a code. If this
      was not you, sign in and check who has admin rights under Admin → People.
      """)

    with {:ok, _} <- Mailer.deliver_configured(email), do: {:ok, email}
  end

  @doc """
  Tells the address an account used to have that an admin moved it elsewhere.
  """
  def deliver_email_changed(old_address, user, by) do
    email =
      new()
      |> to(old_address)
      |> from(Mailer.from())
      |> subject("Your Slipdock address has been changed")
      |> text_body("""
      #{Slipdock.Accounts.User.display_name(by)} (#{by.email}), an admin of this
      Slipdock server, has changed the address on your account from this one to
      #{user.email}. Sign-in links now go there.

      If you did not ask for this, reply to whoever runs the server.
      """)

    with {:ok, _} <- Mailer.deliver_configured(email), do: {:ok, email}
  end

  @doc """
  Tells somebody that an admin has been given access to their boards.

  Sent when it is opened, not afterwards. Support access that the person finds
  out about later is the thing this whole mechanism exists to prevent.
  """
  def deliver_support_notice(subject, admin, session) do
    email =
      new()
      |> to({subject.name || subject.email, subject.email})
      |> from(Mailer.from())
      |> subject("Somebody has been given access to your Slipdock boards")
      |> text_body("""
      #{Slipdock.Accounts.User.display_name(admin)} (#{admin.email}), an admin of this
      Slipdock server, has been given read access to your boards until
      #{session.expires_at} UTC.

      The reason given was: #{session.reason}

      If that is not what you expected, reply to this message and ask.
      """)

    Logger.info("Told #{subject.email} that #{admin.email} has support access.")

    with {:ok, _} <- Mailer.deliver_configured(email), do: {:ok, email}
  end

  # The HTML part of a code email: the code in its own large element at the
  # top, the way the senders whose codes Gmail offers to copy lay it out, then
  # the paragraphs. `{:link, text, url}` is a paragraph with a link under it.
  # Everything is escaped: names and reasons come from people.
  defp code_html(code, paragraphs) do
    head =
      case code do
        nil ->
          ""

        {label, value} ->
          ~s(<p style="margin:0 0 4px">#{esc(label)}</p>) <>
            ~s(<p style="margin:0 0 24px;font-size:32px;font-weight:bold;letter-spacing:4px">) <>
            esc(value) <> "</p>"
      end

    body =
      Enum.map_join(paragraphs, "", fn
        {:link, text, url} ->
          ~s(<p>#{esc(text)}<br><a href="#{esc(url)}">#{esc(url)}</a></p>)

        text ->
          "<p>#{esc(text)}</p>"
      end)

    ~s(<!DOCTYPE html><html><body style="font-family:sans-serif;font-size:15px">) <>
      head <> body <> "</body></html>"
  end

  defp esc(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
