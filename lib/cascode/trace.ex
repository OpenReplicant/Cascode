defmodule Cascode.Trace do
  @moduledoc """
  How long each part of a decision took, as [OpenTelemetry](https://opentelemetry.io) traces, sent to whatever takes OTLP over HTTP as JSON: an OpenTelemetry Collector,
  or Morphogen by itself.

      children = [
        {Cascode.Trace, name: :traces, url: "http://127.0.0.1:4318"},
        {Cascode.Session, name: :assistant, loop: [hooks: [{:trace, :traces}]] ++ loop}
      ]

  A trace is one decision (`decide`), and in it each level that was asked (`tier NAME`), each run of an agent (`invoke_agent NAME`), its calls of a model (`chat MODEL`) and of
  tools (`execute_tool NAME`), called as the [conventions for generative AI](https://github.com/open-telemetry/semantic-conventions/blob/v1.38.0/docs/gen-ai/gen-ai-spans.md) say, 1.38.0. An event
  that has a `traceparent` goes on with that trace, and each request to a model carries one, so that what the gateway sends is in the same trace.

  **No content.** A trace has names, times, counts, costs and the ledger's numbers: not what was asked or answered, what a tool was given or gave, or the words of an error. The names
  are those of your levels, agents, models and tools. A conversation off the record has no hooks, so it is not traced.

  **Nothing waits for it, and nothing needs it.** What the loop knows is in the ledger. A trace that cannot be sent is tried again for as long as there is room for it (`:most`), then the oldest go;
  one that a crash cut off has no end and is not sent.

  Options, beside `:name`: `:url` (where `/v1/traces` is), `:service` (`"cascode"`), `:headers` (a function that returns them, for a receiver that wants a key), `:every` (1,000 ms), `:most` (4,096 spans)
  and `:retry_most` (60,000 ms).
  """
  use GenServer
  require Logger
  alias Cascode.{HTTP, JSON}

  @enforce_keys [:to, :trace]
  defstruct [:to, :trace, :span, :parent, :name, :at, :started, kind: 1, about: %{}]

  # the most spans in one request
  @each 512

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  ## In the loop. The span that is open travels among the hooks, which go wherever something can be traced

  @doc false
  # where a trace begins: with the one an event came with, if it did
  def from(%{"traceparent" => "00-" <> <<trace::binary-size(32), "-", span::binary-size(16), "-", _::binary-size(2)>>}) do
    if hex?(trace) and hex?(span), do: {trace, span}, else: from(nil)
  end

  def from(_), do: {id(16), nil}

  defp hex?(text), do: text =~ ~r/\A[0-9a-f]+\z/ and text =~ ~r/[^0]/

  @doc false
  def open(hooks, name, about \\ %{}, opts \\ []) do
    Enum.map(hooks, fn
      {:trace, to} ->
        up =
          case to do
            %__MODULE__{} -> to
            _ -> with({trace, span} <- opts[:from] || from(nil), do: %__MODULE__{to: to, trace: trace, span: span})
          end

        kind = if opts[:client], do: 3, else: 1

        {:trace,
         %{up | parent: up.span, span: id(8), name: name, kind: kind, about: about}
         |> Map.merge(%{at: System.system_time(:nanosecond), started: System.monotonic_time(:nanosecond)})}

      hook ->
        hook
    end)
  end

  @doc false
  # `error` is a class of error, never its words
  def close(hooks, about \\ %{}, error \\ nil) do
    for {:trace, %__MODULE__{at: at} = s} when at != nil <- hooks do
      GenServer.cast(s.to, {:span, span(s, System.monotonic_time(:nanosecond) - s.started, about, error)})
    end

    :ok
  end

  @doc false
  # how long the open span has been open, in ms
  def ms(hooks) do
    Enum.find_value(hooks, fn
      {:trace, %__MODULE__{started: t}} when t != nil -> (System.monotonic_time(:nanosecond) - t) / 1_000_000
      _ -> nil
    end)
  end

  @doc false
  def headers(hooks),
    do:
      for(
        {:trace, %__MODULE__{span: span} = s} when span != nil <- hooks,
        do: {"traceparent", "00-#{s.trace}-#{span}-01"}
      )
      |> Enum.take(1)

  @doc false
  # a level is asked in the process that decides, with options from before: it finds the open span here
  def here(hooks), do: Process.put(__MODULE__, for({:trace, _} = t <- hooks, do: t))

  @doc false
  def with_here(hooks) do
    case Process.get(__MODULE__, []) do
      [] -> hooks
      open -> open ++ Enum.reject(hooks, &match?({:trace, _}, &1))
    end
  end

  defp span(s, took, about, error) do
    about = if error, do: Map.put(about, "error.type", error), else: about

    %{
      "traceId" => s.trace,
      "spanId" => s.span,
      "name" => s.name,
      "kind" => s.kind,
      "startTimeUnixNano" => Integer.to_string(s.at),
      "endTimeUnixNano" => Integer.to_string(s.at + max(took, 0)),
      "attributes" => for({k, v} <- Map.merge(s.about, about), v != nil, do: attribute(k, v)),
      "status" => if(error, do: %{"code" => 2}, else: %{})
    }
    |> then(&if(s.parent, do: Map.put(&1, "parentSpanId", s.parent), else: &1))
  end

  defp attribute(k, v), do: %{"key" => k, "value" => value(v)}
  defp value(v) when is_boolean(v), do: %{"boolValue" => v}
  defp value(v) when is_integer(v), do: %{"intValue" => Integer.to_string(v)}
  defp value(v) when is_float(v), do: %{"doubleValue" => v}
  defp value(v), do: %{"stringValue" => to_string(v)}

  defp id(bytes), do: bytes |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

  ## The process that sends them

  @impl true
  def init(opts) do
    opts =
      Cascode.Options.validate!(opts, [
        :url,
        :headers,
        service: "cascode",
        every: 1_000,
        most: 4_096,
        retry_most: 60_000
      ])

    url = opts |> Cascode.Options.fetch!(:url) |> to_string() |> String.trim_trailing("/")
    String.starts_with?(url, ["http://", "https://"]) || raise ArgumentError, ":url must be an http:// or https:// url"

    (is_nil(opts[:headers]) or is_function(opts[:headers], 0)) ||
      raise ArgumentError, ":headers must be a function of no arguments"

    for name <- [:every, :most, :retry_most],
        not (is_integer(opts[name]) and opts[name] > 0),
        do: raise(ArgumentError, ":#{name} must be a number above 0")

    Process.flag(:trap_exit, true)
    {:ok, %{opts: Map.new(opts), url: url <> "/v1/traces", spans: :queue.new(), n: 0, going: false, wait: nil}}
  end

  @impl true
  def handle_cast({:span, span}, s) do
    s = %{s | spans: :queue.in(span, s.spans), n: s.n + 1}
    s = if s.n > s.opts.most, do: %{s | spans: :queue.drop(s.spans), n: s.n - 1}, else: s
    {:noreply, later(s, s.opts.every)}
  end

  @impl true
  def handle_info(:go, s), do: {:noreply, go(%{s | going: false}, 10_000)}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s), do: if(s.n > 0, do: go(s, 2_000))

  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  defp later(%{going: true} = s, _), do: s

  defp later(s, ms) do
    Process.send_after(self(), :go, ms)
    %{s | going: true}
  end

  defp go(%{n: 0} = s, _), do: s

  defp go(s, ms) do
    {now, rest} = :queue.split(min(s.n, @each), s.spans)

    case post(s, :queue.to_list(now), ms) do
      :later ->
        if s.wait == nil, do: Logger.warning("Cascode.Trace: the traces are not taken now; they are sent again")
        wait = min((s.wait || s.opts.every) * 2, s.opts.retry_most)
        later(%{s | wait: wait}, wait)

      done ->
        with {:no, status} <- done, do: Logger.warning("Cascode.Trace: traces were refused (#{status}) and are dropped")
        go(%{s | spans: rest, n: :queue.len(rest), wait: nil}, ms)
    end
  end

  # which answers mean that it may be sent again is OTLP's to say
  defp post(s, spans, ms) do
    body = %{
      "resourceSpans" => [
        %{
          "resource" => %{"attributes" => [attribute("service.name", s.opts.service)]},
          "scopeSpans" => [%{"scope" => %{"name" => "cascode"}, "spans" => spans}]
        }
      ]
    }

    headers = if s.opts[:headers], do: s.opts.headers.(), else: []

    case HTTP.fetch("POST", s.url, [{"content-type", "application/json"} | headers], JSON.encode!(body), ms) do
      {:ok, status, _} when status in 200..299 -> :ok
      {:ok, status, _} when status in [429, 502, 503, 504] -> :later
      {:ok, status, _} -> {:no, status}
      {:error, _} -> :later
    end
  rescue
    _ -> :later
  end
end
