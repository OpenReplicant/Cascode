defmodule Cascode.Source.Web do
  @moduledoc """
  A source of events that looks at a web address now and then: whether a service answers, or a page has changed. It asks
  no model, and tells only of what is not as it was.

      children = [
        {Cascode.Session, name: :assistant, loop: loop},
        {Cascode.Source.Web, session: :assistant, source: "shop", url: "http://127.0.0.1:8080/health", every: 30_000}
      ]

  Its events, from `:source`:

  - `web.up`: it answers with a status from 200 to 299; `data` has the `status` and what it `was` (`"unknown"`, `"down"`);
  - `web.down`: it does not; `data` has the `error`, or the `status`, and what it `was`;
  - `web.changed`, with `:text`: it answered before too, and now with another text.

  With `:text`, the most characters of it, `data` also has the `text` of the answer. What it says is data, never an address
  to go to: only `:url` is asked for. A redirect is followed on the same scheme, host and port; one to anywhere else counts
  as down. The first look after a start is always told of.

  Options, beside `:session` and `:name`: `:url` (`http://` or `https://`), `:source` (default the url), `:every` (30,000
  ms), `:text` (0), `:timeout` (10,000 ms, for the whole answer) and `:untrusted` (`false`): say `true` when the text is by strangers
  (`Cascode.System2.Guard`).
  """
  use GenServer
  alias Cascode.{HTTP, Source}

  @redirects [301, 302, 303, 307, 308]

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @impl true
  def init(opts) do
    url = Cascode.Options.fetch!(opts, :url)

    match?(%URI{scheme: s, host: <<_, _::binary>>} when s in ~w(http https), URI.parse(url)) ||
      raise ArgumentError, ":url is an address"

    s = %{
      session: Cascode.Options.fetch!(opts, :session),
      source: opts[:source] || url,
      url: url,
      every: opts[:every] || 30_000,
      text: opts[:text] || 0,
      timeout: opts[:timeout] || 10_000,
      untrusted: opts[:untrusted] == true,
      was: "unknown",
      read: nil
    }

    {:ok, s, {:continue, :look}}
  end

  @impl true
  def handle_continue(:look, s), do: handle_info(:look, s)

  @impl true
  def handle_info(:look, s) do
    s = if Source.on?(s.session, s.source), do: look(s), else: s
    Process.send_after(self(), :look, s.every)
    {:noreply, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp look(s) do
    {now, data} = s |> ask(s.url, 3) |> seen(s)
    read = data["text"]

    type =
      cond do
        now != s.was -> "web." <> now
        now == "up" and read != s.read -> "web.changed"
        true -> nil
      end

    data = if type == "web.changed", do: data, else: Map.put(data, "was", s.was)

    if type == nil or
         Source.tell(s.session, %{"type" => type, "source" => s.source, "data" => data},
           replace: true,
           untrusted: s.untrusted
         ) == :ok,
       do: %{s | was: now, read: read},
       else: s
  end

  defp seen({:ok, status, _, body}, s) when status in 200..299,
    do:
      {"up",
       if(s.text > 0, do: %{"status" => status, "text" => Source.text(body, s.text)}, else: %{"status" => status})}

  defp seen({:ok, status, _, _}, _) when status in @redirects,
    do: {"down", %{"status" => status, "error" => "it sends to another address, which is not followed"}}

  defp seen({:ok, status, _, _}, _), do: {"down", %{"status" => status}}
  defp seen({:error, why}, _), do: {"down", %{"error" => HTTP.why(why)}}

  defp ask(s, url, left) do
    # at most four bytes to a character
    answer = HTTP.ask("GET", url, [{"user-agent", "cascode"}], "", timeout: s.timeout, most: max(s.text * 4, 1))

    with {:ok, status, %{"location" => to}, _} when status in @redirects and left > 0 <- answer,
         {:ok, next} <- URI.new(to),
         next = URI.merge(url, next),
         true <- same?(next, URI.parse(url)) do
      ask(s, URI.to_string(%{next | fragment: nil}), left - 1)
    else
      _ -> answer
    end
  end

  defp same?(a, b), do: {a.scheme, a.host, a.port, a.userinfo} == {b.scheme, b.host, b.port, b.userinfo}
end
