defmodule Slipdock.Accounts.UserNotifierTest do
  # The code emails are laid out so Gmail offers to copy the code (#4775):
  # Gmail publishes no header for that, so what is pinned here is the layout
  # its heuristic reads: the code first, in the subject, the text and the HTML.
  use Slipdock.DataCase, async: true

  alias Slipdock.Accounts.{User, UserNotifier}

  @url "https://k/login/abc-def"

  defp user(name \\ "Ada <Admin>"), do: %User{email: "ada@example.com", name: name}

  describe "the sign-in email" do
    test "opens with the code, in the subject, the text and the HTML" do
      {:ok, email} = UserNotifier.deliver_magic_link(user(), @url, "042137")

      assert email.subject == "042137 is your Slipdock sign-in code"

      assert [first | _] = String.split(email.text_body, "\n")
      assert first == "Your Slipdock sign-in code is 042137"
      # Everything the text said before is still there, after the code.
      assert email.text_body =~ "Hi Ada <Admin>,"
      assert email.text_body =~ @url
      assert email.text_body =~ ~r/expires in \d+ minutes/

      html = email.html_body
      {code_at, _} = :binary.match(html, "042137")
      {hi_at, _} = :binary.match(html, "Hi Ada")
      assert code_at < hi_at
      assert html =~ ~s(<a href="#{@url}">)
      # A person's name is escaped, never markup.
      assert html =~ "Ada &lt;Admin&gt;"
      refute html =~ "<Admin>"
    end

    test "without a code, it is the link alone, with no empty code line" do
      {:ok, email} = UserNotifier.deliver_magic_link(user(nil), @url)

      assert email.subject == "Your Slipdock sign-in link"
      assert String.starts_with?(email.text_body, "Hi,\n")
      refute email.text_body =~ "code"
      assert email.text_body =~ @url
      refute email.html_body =~ "code"
      assert email.html_body =~ ~s(<a href="#{@url}">)
    end
  end

  describe "the admin-address confirmation" do
    test "opens with the code, in the subject, the text and the HTML" do
      by = %User{email: "owner@example.com", name: "Owner"}
      {:ok, email} = UserNotifier.deliver_admin_email_change("new@example.com", "550912", by)

      assert email.subject == "550912 confirms you as the Slipdock admin address"

      assert hd(String.split(email.text_body, "\n")) ==
               "Your Slipdock confirmation code is 550912"

      assert email.text_body =~ "owner@example.com"
      assert email.text_body =~ "Type it under Admin to confirm"

      {code_at, _} = :binary.match(email.html_body, "550912")
      {who_at, _} = :binary.match(email.html_body, "owner@example.com")
      assert code_at < who_at
    end
  end
end
