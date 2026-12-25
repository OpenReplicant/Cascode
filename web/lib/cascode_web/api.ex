defmodule CascodeWeb.API do
  @moduledoc """
  The session for scripts: JSON in, JSON out, after the same sign-in as the pages. A request must say
  `content-type: application/json`, or it is 415: a page of another site cannot send that without being let.

  - `POST /api/say` `{"text", "wait"}`: the turn, once it has ended with `wait: true`; else `{"id"}`;
  - `POST /api/event` `{"event", "replace", "wait"}`: an event from a source (`Cascode.Event`: `type` and `source` at
    least), answered as `say` is; with `replace: true` it takes the place of one like it that has not been started; 429
    past the source's limit;
  - `GET /api/settings`, `POST /api/settings` `{"interrupt", "messages"}`: how it cuts in (`Cascode.Session.configure/2`);
  - `POST /api/interrupt`, `POST /api/new`: `{}`;
  - `POST /api/rate` `{"id", "good", "note"}` and `POST /api/answer` `{"id", "yes", "note"}`;
  - `POST /api/outcome` `{"decision"}` or `{"event", "source"}`, with `{"outcome": {"source", "result", ...}}`: what came
    of a decision, from whoever saw it (`Cascode.Session.outcome/3`); `{"decision"}`, its number, or 404 when there is
    none yet. The session writes its own for each decision (`Cascode.Session.Outcome`), so its source, `"session"`, is 400;
  - `POST /api/preview` `{"event"}`: what would be decided and done, without doing it (`Cascode.Session.preview/2`);
  - `GET /api/stats`: how it is doing (`Cascode.Session.Stats`);
  - `POST /api/reset` `{"names"}`: takes back what was set, all of it or the settings named;
  - `GET /api/view`: `{"turns", "asking", "now"}`; `now` is what is active, null without a picture of now.

  Each of these is there for every environment too, as `/api/environments/NAME/event` and so on. An event sent here may only
  be of a source that the environment takes from other programs (`"from": "post"`); one of a source that is off is 409.

  A bad request is 400, an unknown number 404, a session that is not there 503, each with `{"message"}`.
  """
  use Plug.Router
  alias Cascode.Session

  plug :environment
  plug :match
  plug :dispatch

  # the same paths after the name of an environment are about that one
  defp environment(%{path_info: ["environments", name | rest]} = conn, _) do
    case List.keyfind(Application.get_env(:cascode_web, :environments, []), name, 0) do
      {_, server} -> %{Plug.Conn.put_private(conn, :cascode_server, server) | path_info: rest}
      nil -> conn |> error(404, "no such environment") |> Plug.Conn.halt()
    end
  end

  defp environment(conn, _), do: conn

  get "/stats" do
    up(conn, fn s -> send_json(conn, 200, Session.stats(s)) end)
  end

  post "/preview" do
    with {:ok, body} <- body(conn), {:ok, event} <- object(body["event"]) do
      up(conn, fn s ->
        case Session.preview(s, event) do
          {:ok, about} -> send_json(conn, 200, about)
          {:error, why} -> error(conn, 400, why)
        end
      end)
    else
      {:error, conn} -> conn
      {:bad, why} -> error(conn, 400, why)
    end
  end

  post "/reset" do
    with_body(conn, fn body ->
      if body["names"] == nil or (is_list(body["names"]) and Enum.all?(body["names"], &is_binary/1)) do
        up(conn, fn s ->
          {:ok, all} = Session.reset(s, body["names"])
          send_json(conn, 200, all)
        end)
      else
        error(conn, 400, "names is a list of settings")
      end
    end)
  end

  get "/view" do
    up(conn, fn s -> send_json(conn, 200, Session.view(s)) end)
  end

  post "/say" do
    with {:ok, body} <- body(conn), {:ok, text} <- text(body["text"]), {:ok, wait} <- flag(body, "wait", false) do
      up(conn, fn s ->
        case Session.say(s, text) do
          {:ok, id} when wait -> turn(conn, Session.await(s, id))
          {:ok, id} -> send_json(conn, 200, %{id: id})
          {:error, why} -> error(conn, 400, why)
        end
      end)
    else
      {:error, conn} -> conn
      {:bad, why} -> error(conn, 400, why)
    end
  end

  post "/event" do
    with {:ok, body} <- body(conn),
         {:ok, event} <- object(body["event"]),
         {:ok, replace} <- flag(body, "replace", false),
         {:ok, wait} <- flag(body, "wait", false) do
      up(conn, fn s ->
        case Session.event(s, event, replace: replace, posted: true) do
          {:ok, id} when wait -> turn(conn, Session.await(s, id))
          {:ok, id} -> send_json(conn, 200, %{id: id})
          {:error, {:too_many, why}} -> error(conn, 429, why)
          {:error, {:off, why}} -> error(conn, 409, why)
          {:error, why} -> error(conn, 400, why)
        end
      end)
    else
      {:error, conn} -> conn
      {:bad, why} -> error(conn, 400, why)
    end
  end

  get "/settings" do
    up(conn, fn s -> send_json(conn, 200, Session.settings(s)) end)
  end

  post "/settings" do
    with_body(conn, fn body ->
      up(conn, fn s ->
        case Session.configure(s, body) do
          {:ok, all} -> send_json(conn, 200, all)
          {:error, why} -> error(conn, 400, why)
        end
      end)
    end)
  end

  post "/interrupt" do
    with_body(conn, fn _ -> up(conn, fn s -> Session.interrupt(s) && send_json(conn, 200, %{}) end) end)
  end

  post "/new" do
    with_body(conn, fn _ -> up(conn, fn s -> Session.new(s) && send_json(conn, 200, %{}) end) end)
  end

  post "/rate" do
    with_body(conn, fn body ->
      with {:ok, id} <- id(body), {:ok, good} <- flag(body, "good", nil), {:ok, note} <- note(body) do
        up(conn, fn s -> result(conn, Session.rate(s, id, good, note)) end)
      else
        {:bad, why} -> error(conn, 400, why)
      end
    end)
  end

  post "/outcome" do
    with {:ok, body} <- body(conn), {:ok, outcome} <- outcome(body["outcome"]) do
      up(conn, fn s ->
        case Session.outcome(s, Map.delete(body, "outcome"), outcome) do
          {:ok, seq} -> send_json(conn, 200, %{decision: seq})
          {:error, {:missing, why}} -> error(conn, 404, why)
          {:error, why} -> error(conn, 400, why)
        end
      end)
    else
      {:error, conn} -> conn
      {:bad, why} -> error(conn, 400, why)
    end
  end

  post "/answer" do
    with_body(conn, fn body ->
      with {:ok, id} <- id(body), {:ok, yes} <- flag(body, "yes", nil), {:ok, note} <- note(body) do
        up(conn, fn s -> result(conn, Session.answer(s, id, yes, note)) end)
      else
        {:bad, why} -> error(conn, 400, why)
      end
    end)
  end

  match _ do
    error(conn, 404, "no such path")
  end

  defp with_body(conn, fun) do
    case body(conn) do
      {:ok, body} -> fun.(body)
      {:error, conn} -> conn
    end
  end

  # a body that is an object; an empty one is `{}`
  defp body(conn) do
    case Plug.Conn.get_req_header(conn, "content-type") do
      ["application/json" <> rest] when rest == "" or binary_part(rest, 0, 1) in [";", " "] ->
        case Plug.Conn.read_body(conn, length: 100_000) do
          {:ok, "", _} -> {:ok, %{}}
          {:ok, raw, _} -> decode(conn, raw)
          _ -> {:error, error(conn, 400, "the body is too long or was not read")}
        end

      _ ->
        {:error, error(conn, 415, "send content-type: application/json")}
    end
  end

  defp decode(conn, raw) do
    case JSON.decode(raw) do
      {:ok, %{} = body} -> {:ok, body}
      _ -> {:error, error(conn, 400, "the body is not a JSON object")}
    end
  end

  defp text(text) when is_binary(text),
    do: if(String.trim(text) == "", do: {:bad, "text is empty"}, else: {:ok, String.trim(text)})

  defp text(_), do: {:bad, "text is missing"}

  defp turn(conn, nil), do: error(conn, 404, "the turn was forgotten")
  defp turn(conn, turn), do: send_json(conn, 200, turn)

  defp object(%{} = event), do: {:ok, event}
  defp object(_), do: {:bad, "event must be a JSON object"}
  defp outcome(%{} = outcome), do: {:ok, outcome}
  defp outcome(_), do: {:bad, "outcome must be a JSON object"}

  defp flag(body, key, default) do
    case Map.fetch(body, key) do
      {:ok, value} when is_boolean(value) -> {:ok, value}
      :error when default != nil -> {:ok, default}
      _ -> {:bad, "#{key} must be true or false"}
    end
  end

  defp id(%{"id" => id}) when is_integer(id), do: {:ok, id}
  defp id(_), do: {:bad, "id must be a number"}

  defp note(%{"note" => note}) when is_binary(note), do: {:ok, note}
  defp note(%{"note" => nil}), do: {:ok, nil}
  defp note(%{"note" => _}), do: {:bad, "note must be text"}
  defp note(_), do: {:ok, nil}

  defp result(conn, :ok), do: send_json(conn, 200, %{})
  defp result(conn, {:error, _}), do: error(conn, 404, "no such decision, or nothing waits under that number")

  defp up(conn, fun) do
    server = conn.private[:cascode_server] || Application.fetch_env!(:cascode_web, :session)

    cond do
      server == nil ->
        error(conn, 404, "there is no session of its own here: name an environment, /api/environments/NAME/...")

      GenServer.whereis(server) == nil ->
        error(conn, 503, "the session is not answering")

      true ->
        fun.(server)
    end
  catch
    :exit, _ -> error(conn, 503, "the session is not answering")
  end

  defp error(conn, status, message), do: send_json(conn, status, %{message: message})

  defp send_json(conn, status, term) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, term |> clean() |> JSON.encode!())
  end

  # `:mark` is for the session's own use
  defp clean(%{mark: _} = turn), do: turn |> Map.delete(:mark) |> clean()
  defp clean(%{} = map) when not is_struct(map), do: Map.new(map, fn {k, v} -> {k, clean(v)} end)
  defp clean(list) when is_list(list), do: Enum.map(list, &clean/1)
  defp clean(other), do: other
end
