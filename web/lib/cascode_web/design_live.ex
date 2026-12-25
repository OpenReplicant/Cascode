defmodule CascodeWeb.DesignLive do
  @moduledoc """
  An environment as something to work on (`Cascode.Environment.Design`): all that decides in it on a map (`CascodeWeb.Cascade`), with how many of the last
  events went through each part. A part that is picked is changed beside the map, or a model is asked for a change
  (`Cascode.Environment.Designer`). Either makes a draft, which is tried on what has happened. Nothing runs with it until a person saves it, which only an
  environment started with `design: true` takes; of another the page gives the text for its file.
  """
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias Cascode.{Patch, Session}
  alias Cascode.Environment.{Design, Designer}
  alias CascodeWeb.{Cascade, Conditions, Feed, Fields}
  alias Phoenix.LiveView.JS

  # so many decisions are tried, and so many of them shown
  @past 200
  @shown 30
  # new ones are looked at together
  @soon 2_000

  @always %{"when" => %{"all" => []}, "action" => ""}

  @impl true
  def mount(params, session, socket) do
    case Feed.join(socket, params, session) do
      {:none, path} ->
        {:ok, redirect(socket, to: path)}

      socket ->
        first = %{
          design: nil,
          draft: nil,
          undo: [],
          past: [],
          part: nil,
          follow: nil,
          wrong: [],
          compared: nil,
          changes: [],
          map: nil,
          said: nil,
          talk: [],
          asking_for: nil,
          model?: false,
          may: nil,
          saving: false,
          looking: false
        }

        {:ok, socket |> assign(first) |> assign(page_title: "Design: #{socket.assigns.title}") |> open()}
    end
  end

  # what runs, as it is now; a draft that was begun stays
  defp open(socket) do
    s = socket.assigns.session

    with %{} = env <- Feed.known(s), {:ok, design} <- Design.open(s) do
      socket
      |> assign(env: env, title: env.title, design: design, draft: socket.assigns.draft || design)
      |> assign(may: Design.open?(env), model?: Designer.there?(s, env), past: Session.past(s, @past))
      |> look()
    else
      _ -> socket
    end
  catch
    :exit, _ -> socket
  end

  # all that is said of a draft
  defp look(%{assigns: %{draft: nil}} = socket), do: socket

  defp look(%{assigns: %{env: env, design: design, draft: draft, past: past}} = socket) do
    wrong = Design.wrong(env, draft)
    # one that is wrong may not be one that can be walked
    compared = tried(fn -> Design.compare(design, draft, past) end)
    part = if socket.assigns.part && there?(draft, socket.assigns.part), do: socket.assigns.part

    way =
      with seq when seq != nil <- socket.assigns.follow, %{} = p <- Enum.find(past, &(&1["seq"] == seq)) do
        tried(fn -> Design.trace(draft, p["input"], p["tried"] || []) end)
      end

    map =
      Cascade.of(draft,
        counts: if(compared, do: compared.counts),
        way: if(way, do: way.path),
        changed: &changed?(design, draft, &1)
      )

    assign(socket,
      wrong: wrong,
      compared: compared,
      part: part,
      map: map,
      changes: tried(fn -> Design.changes(design, draft) end) || []
    )
  end

  defp tried(fun) do
    fun.()
  rescue
    _ -> nil
  end

  @bands ~w(/environment/senses /environment/actions)
  defp there?(draft, part), do: part in @bands or match?({:ok, _}, Patch.get(draft, part))

  # a rule is known by what it says, since its place moves with the others; the rest by its place
  defp changed?(design, draft, id) do
    case Regex.run(~r{\A(.*/rules)/(\d+)(/action)?\z}, id) do
      [_, rules, i | _] ->
        with {:ok, now} <- Patch.get(draft, rules),
             {:ok, was} when is_list(was) <- Patch.get(design, was_at(design, draft, rules)),
             do: Enum.at(now, String.to_integer(i)) not in was,
             else: (_ -> true)

      nil ->
        shallow(Patch.get(draft, id)) != shallow(Patch.get(design, was_at(design, draft, id)))
    end
  end

  # the same level, though another came before it
  defp was_at(design, draft, id) do
    with [_, i, rest] <- Regex.run(~r{\A/environment/levels/(\d+)(.*)\z}s, id),
         %{"level" => level} <- Enum.at(draft["environment"]["levels"], String.to_integer(i)),
         place when place != nil <- Enum.find_index(design["environment"]["levels"] || [], &(&1["level"] == level)),
         do: "/environment/levels/#{place}#{rest}",
         else: (_ -> id)
  end

  defp shallow({:ok, %{"then" => arms} = node}),
    do: {Map.drop(node, ~w(then else)), if(is_map_key(node, "ask"), do: Map.keys(arms))}

  defp shallow(other), do: other

  ## What happens in the environment

  @impl true
  def handle_info({Session, _, {:turn, _}} = msg, socket) do
    {:noreply, socket} = Feed.info(msg, socket)
    if socket.assigns.looking, do: {:noreply, socket}, else: {:noreply, soon(socket)}
  end

  def handle_info(:look, socket) do
    socket = assign(socket, looking: false)
    {:noreply, socket |> assign(past: Session.past(socket.assigns.session, @past)) |> look()}
  catch
    :exit, _ -> {:noreply, socket}
  end

  def handle_info(msg, socket) do
    was = socket.assigns.up
    {:noreply, socket} = Feed.info(msg, socket)
    # it is there again, perhaps as another
    {:noreply, if(socket.assigns.up == true and was != true, do: open(socket), else: socket)}
  end

  defp soon(socket) do
    Process.send_after(self(), :look, @soon)
    assign(socket, looking: true)
  end

  ## What a person does

  @impl true
  def handle_event("part", params, socket) do
    part = params["part"]
    known = part && socket.assigns.map && Enum.any?(socket.assigns.map.parts, &(&1.id == part))
    {:noreply, assign(socket, part: if(known, do: part), said: nil)}
  end

  def handle_event("follow", %{"seq" => seq}, socket) do
    seq = with({n, ""} <- Integer.parse(seq), do: n, else: (_ -> nil))
    {:noreply, socket |> assign(follow: if(seq != socket.assigns.follow, do: seq)) |> look()}
  end

  # a question of a rule, a tree or a trigger, and what a rule answers
  def handle_event("set", %{"at" => at} = p, socket) do
    with {:ok, now} <- Patch.get(socket.assigns.draft, at), {:ok, value} <- filled(now, p) do
      change(socket, [%{"op" => "replace", "path" => at, "value" => value}])
    else
      {:error, why} -> {:noreply, assign(socket, said: {:bad, why})}
    end
  end

  def handle_event("json", %{"at" => at, "value" => text}, socket) do
    case JSON.decode(text) do
      {:ok, value} -> change(socket, [%{"op" => "replace", "path" => at, "value" => value}])
      _ -> {:noreply, assign(socket, said: {:bad, "this is not JSON"})}
    end
  end

  def handle_event("text", %{"at" => at, "value" => text}, socket),
    do: change(socket, [%{"op" => "replace", "path" => at, "value" => String.trim(text)}])

  def handle_event("add", p, socket) do
    case added(p, socket.assigns.draft) do
      {:ok, at, value} ->
        change(socket, [%{"op" => "add", "path" => at, "value" => value}], picked(at, socket.assigns.draft))

      {:error, why} ->
        {:noreply, assign(socket, said: {:bad, why})}
    end
  end

  def handle_event("remove", %{"at" => at}, socket), do: change(socket, [%{"op" => "remove", "path" => at}], nil)

  # a question of a tree goes, and what followed a no takes its place
  def handle_event("unask", %{"at" => at}, socket) do
    with {:ok, %{"else" => node}} <- Patch.get(socket.assigns.draft, at),
         do: change(socket, [%{"op" => "replace", "path" => at, "value" => node}]),
         else: (_ -> {:noreply, socket})
  end

  # what was here is what follows a no
  def handle_event("ask first", %{"at" => at}, socket) do
    with {:ok, node} <- Patch.get(socket.assigns.draft, at) do
      question = %{"if" => %{"field" => "type", "exists" => true}, "then" => %{"abstain" => true}, "else" => node}
      change(socket, [%{"op" => "replace", "path" => at, "value" => question}])
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("move", %{"at" => at, "by" => by}, socket) when by in ~w(-1 1) do
    {list, i} = place(at)
    to = i + String.to_integer(by)

    with {:ok, all} when is_list(all) <- Patch.get(socket.assigns.draft, list), true <- to in 0..(length(all) - 1)//1 do
      change(socket, [%{"op" => "move", "from" => at, "path" => "#{list}/#{to}"}], "#{list}/#{to}")
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("undo", _, %{assigns: %{undo: [draft | rest], asking_for: nil}} = socket),
    do: {:noreply, socket |> assign(draft: draft, undo: rest, said: nil) |> look()}

  def handle_event("again", _, %{assigns: %{asking_for: nil}} = socket) do
    undo = [socket.assigns.draft | socket.assigns.undo]
    {:noreply, socket |> assign(draft: socket.assigns.design, undo: undo, said: nil) |> look()}
  end

  def handle_event("ask", %{"words" => words}, %{assigns: %{asking_for: nil, draft: %{} = draft}} = socket) do
    case String.trim(words) do
      "" ->
        {:noreply, socket}

      words ->
        %{session: session, part: part, past: past, talk: talk} = socket.assigns
        earlier = for t <- Enum.reverse(talk), t.reply, do: %{"text" => t.text, "reply" => t.reply}
        ask = fn -> Designer.ask(session, draft, words, earlier: Enum.take(earlier, -4), part: part, past: past) end
        {:noreply, socket |> assign(asking_for: words, said: nil) |> start_async(:ask, ask)}
    end
  end

  def handle_event("stop", _, socket), do: {:noreply, socket |> cancel_async(:ask) |> assign(asking_for: nil)}

  def handle_event("save", params, %{assigns: %{asking_for: nil, saving: false}} = socket) do
    %{session: session, draft: draft, changes: changes} = socket.assigns

    if Enum.any?(changes, & &1.reach) and params["let"] != "true",
      do: {:noreply, assign(socket, said: {:bad, "say first that it may sense, do or reach what is marked"})},
      else:
        {:noreply,
         socket |> assign(saving: true, said: nil) |> start_async(:save, fn -> Design.save(session, draft) end)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:ask, {:ok, {:ok, %{draft: made, said: reply}}}, socket) do
    %{asking_for: words, draft: draft, undo: undo} = socket.assigns
    talk = [%{text: words, reply: reply, changed: made != draft} | socket.assigns.talk]
    undo = if made == draft, do: undo, else: [draft | undo]
    {:noreply, socket |> assign(asking_for: nil, draft: made, undo: undo, talk: talk) |> look()}
  end

  def handle_async(:ask, failed, socket) do
    why = with({:ok, {:error, why}} <- failed, do: why, else: (_ -> "the model's work broke off"))
    talk = [%{text: socket.assigns.asking_for, reply: nil, why: why, changed: false} | socket.assigns.talk]
    {:noreply, assign(socket, asking_for: nil, talk: talk)}
  end

  def handle_async(:save, {:ok, {:ok, how}}, socket) do
    socket = assign(socket, saving: false, undo: [], draft: nil, said: {:good, how})
    # it is taken up here once it answers again; one that only will run with it goes on as it was
    {:noreply, open(socket)}
  end

  def handle_async(:save, failed, socket) do
    why = with({:ok, {:error, why}} <- failed, do: why, else: (_ -> "it could not be written"))
    {:noreply, socket |> assign(saving: false, said: {:bad, why}) |> open()}
  end

  defp change(socket, ops, part \\ :same)

  defp change(%{assigns: %{asking_for: words}} = socket, _, _) when words != nil,
    do: {:noreply, assign(socket, said: {:bad, "the model is working on the draft"})}

  defp change(%{assigns: %{draft: draft}} = socket, ops, part) when draft != nil do
    case Design.patch(draft, ops) do
      {:ok, ^draft} ->
        {:noreply, assign(socket, said: nil)}

      {:ok, made} ->
        part = if part == :same, do: socket.assigns.part, else: part
        {:noreply, socket |> assign(draft: made, undo: [draft | socket.assigns.undo], part: part, said: nil) |> look()}

      {:error, why} ->
        {:noreply, assign(socket, said: {:bad, why})}
    end
  end

  defp change(socket, _, _), do: {:noreply, socket}

  ## What was filled in

  defp filled(now, %{"kind" => "triggers"} = p), do: triggers(now, p)
  defp filled(_, %{"kind" => "abstain"}), do: {:ok, %{"abstain" => true}}
  defp filled(now, %{"kind" => "if"} = p), do: {:ok, Map.put(now, "if", condition(now["if"], p))}

  defp filled(now, %{"kind" => kind} = p) when kind in ~w(rule answer) do
    case Float.parse(p["sure"] || "100") do
      {n, ""} when n >= 0 and n <= 100 ->
        to = if kind == "rule", do: Map.put(now, "when", condition(now["when"], p)), else: %{}
        {:ok, answer(to, String.trim(p["action"] || ""), Float.round(n / 100, 4))}

      _ ->
        {:error, "how sure is a number from 0 to 100"}
    end
  end

  defp filled(_, _), do: {:error, "there is no such form"}

  defp triggers(now, p) do
    with %{"in" => [_ | _]} = on <-
           Conditions.from("all", [%{"field" => p["field"] || "", "op" => "in", "value" => p["values"]}]),
         {priority, ""} <- Integer.parse(p["priority"] || "") do
      {:ok, Map.merge(now, %{"on" => on, "priority" => priority})}
    else
      _ -> {:error, "it needs a field, one value or more, and a whole number"}
    end
  end

  # one that has others within it is not in rows, and stays
  defp condition(was, %{"rows" => %{} = rows} = p) do
    made = Conditions.from(p["join"], for({_, r} <- Enum.sort_by(rows, fn {i, _} -> String.to_integer(i) end), do: r))
    # the same rows are the same condition, however it was written
    if tried(fn -> Conditions.rows(was) end) == Conditions.rows(made), do: was, else: made
  end

  defp condition(was, _), do: was

  # it is sure unless something else is said
  defp answer(to, action, sure) do
    to = Map.put(to, "action", action)
    if sure == 1.0 and to["confidence"] in [nil, 1.0, 1], do: to, else: Map.put(to, "confidence", sure)
  end

  # what is new begins as something that is right, or says what is missing
  defp added(%{"what" => "rule", "at" => at}, _), do: {:ok, at, @always}

  defp added(%{"what" => "level", "level" => level}, draft) when level in ~w(cache rules) do
    levels = draft["environment"]["levels"] || []
    # what was taught comes before the rules, and both before the rest
    at = if level == "cache", do: 0, else: Enum.count(levels, &(&1["level"] == "cache"))

    if levels == [],
      do: {:ok, "/environment/levels", [new(level)]},
      else: {:ok, "/environment/levels/#{at}", new(level)}
  end

  defp added(%{"what" => what, "name" => name}, draft) when what in ~w(sense action skill) do
    name = String.trim(name)
    at = %{"sense" => ["environment", "senses"], "action" => ["environment", "actions"], "skill" => ["skills"]}[what]

    cond do
      name == "" ->
        {:error, "give it a name"}

      match?({:ok, _}, Patch.get(draft, Patch.pointer(at ++ [name]))) ->
        {:error, "there is a #{name} already"}

      what == "action" and draft["environment"]["actions"] == nil ->
        {:ok, Patch.pointer(at), %{"reply" => %{"do" => "reply"}, name => new(what)}}

      true ->
        {:ok, Patch.pointer(at ++ [name]), new(what)}
    end
  end

  defp added(_, _), do: {:error, "there is no such thing to add"}

  defp new("cache"), do: %{"level" => "cache"}
  defp new("rules"), do: %{"level" => "rules", "rules" => [@always]}
  defp new("sense"), do: %{"from" => "timer", "every_ms" => 3_600_000}
  defp new("action"), do: %{"do" => "nothing"}

  defp new("skill"),
    do: %{
      "about" => "",
      "triggers" => %{"on" => %{"field" => "type", "in" => ["message"]}, "priority" => 0},
      "fast_path" => %{
        "tree" => %{
          "if" => %{"field" => "type", "exists" => true},
          "then" => %{"abstain" => true},
          "else" => %{"abstain" => true}
        }
      }
    }

  defp picked("/skills/" <> _ = at, _), do: at <> "/triggers"
  defp picked("/environment/levels" <> _ = at, _), do: if(String.ends_with?(at, "/-"), do: nil, else: at)
  defp picked(at, _), do: at

  defp place(at) do
    [i | list] = at |> String.split("/") |> Enum.reverse()
    {list |> Enum.reverse() |> Enum.join("/"), with({n, ""} <- Integer.parse(i), do: n, else: (_ -> -1))}
  end

  ## The page

  @impl true
  def render(assigns) do
    ~H"""
    <div class="cascode">
      <.header
        base={@base}
        chat={@chat}
        environment={@environment}
        environments={@environments}
        current={:design}
        up={@up}
        title={@title}
      />
      <div :if={is_nil(@draft)} class="page">
        <p class="hint">It is not answering. It is looked for again every 2 s.</p>
      </div>
      <div :if={@draft} class="page wide design">
        <p class="start">
          Each event goes down until something answers. From a question, yes goes to the right and no goes down.
          <span :if={@past != []}>The numbers say how many of the last {many(length(@past))} went through each part.</span>
        </p>
        <div class="mapped">
          <div>
            <CascodeWeb.Map.map
              id="cascade"
              data={@map}
              selected={@part}
              pick="part"
              assets={@environments <> "/assets"}
              label="What is sensed, each rule and each step of a skill in the order they are asked, and what may be done. The same parts are buttons under All parts."
            />
          </div>
          <div class="side">
            <.ask model?={@model?} asking={@asking_for} talk={@talk} part={@part} map={@map} />
            <.draft
              changes={@changes}
              wrong={@wrong}
              compared={@compared}
              undo={@undo != []}
              may={@may}
              saving={@saving}
              said={@said}
              draft={@draft}
              env={@env}
            />
            <section class="card" id="part">
              <button :if={@part} type="button" class="back" phx-click="part">All parts</button>
              <.part id={@part} draft={@draft} map={@map} env={@env} known={Map.keys(@design["skills"])} />
            </section>
          </div>
        </div>
        <.events past={@past} compared={@compared} follow={@follow} draft={@draft} />
      </div>
    </div>
    """
  end

  attr :model?, :boolean, required: true
  attr :asking, :any, required: true
  attr :talk, :list, required: true
  attr :part, :any, required: true
  attr :map, :map, required: true

  # a model that has the design before it
  defp ask(assigns) do
    ~H"""
    <section class="card" id="ask">
      <h2>Ask for a change</h2>
      <p :if={!@model?} class="note">There is no model here to ask. The parts can be changed by hand.</p>
      <form :if={@model?} id="ask-form" phx-submit="ask">
        <textarea
          name="words"
          id={"words-#{length(@talk)}"}
          rows="3"
          aria-label="What should be different"
          placeholder={"What should be different#{if @part, do: " about the part you picked"}?"}
          disabled={@asking != nil}
        ></textarea>
        <button :if={is_nil(@asking)} type="submit" class="yes">Ask</button>
        <button :if={@asking} type="button" phx-click="stop">Stop</button>
      </form>
      <p :if={@asking} class="doing" role="status">{@asking}<br />working on the draft…</p>
      <ol :if={@talk != []} class="talk" aria-live="polite">
        <li :for={t <- @talk}>
          <p class="you">{t.text}</p>
          <div :if={t.reply} class="reply"><.said text={t.reply} /></div>
          <p :if={t.reply && !t.changed} class="note">The draft is as it was.</p>
          <p :if={is_nil(t.reply)} class="bad">{t.why}</p>
        </li>
      </ol>
    </section>
    """
  end

  attr :changes, :list, required: true
  attr :wrong, :list, required: true
  attr :compared, :any, required: true
  attr :undo, :boolean, required: true
  attr :may, :any, required: true
  attr :saving, :boolean, required: true
  attr :said, :any, required: true
  attr :draft, :map, required: true
  attr :env, :any, required: true

  defp draft(assigns) do
    assigns = assign(assigns, reach?: Enum.any?(assigns.changes, & &1.reach))

    ~H"""
    <section :if={@changes != [] or @wrong != [] or @undo or @said} class="card" id="draft">
      <h2>The draft</h2>
      <p :if={match?({:good, _}, @said)} role="status">
        {if elem(@said, 1) == :running, do: "Saved. It runs with it now.", else: "Saved. It is used from its next start on."}
      </p>
      <p :if={match?({:bad, _}, @said)} class="bad" role="alert">{elem(@said, 1)}</p>
      <p :if={@changes == [] and @wrong == [] and is_nil(@said)} class="note">It is the same as what runs.</p>
      <ul :if={@changes != []} class="changes">
        <li :for={c <- @changes} class={c.reach && "reach"}>{change_words(c)}</li>
      </ul>
      <p :if={(@changes != [] and @wrong == [] and @compared) && @compared.of > 0}>
        {effect(@compared)}
      </p>
      <div :if={@wrong != []}>
        <p class="bad">It cannot run yet:</p>
        <ul>
          <li :for={w <- @wrong}>{w}</li>
        </ul>
      </div>
      <form :if={@changes != [] and @wrong == [] and @may == :ok} id="save" phx-submit="save">
        <label :if={@reach?} class="tick">
          <input type="checkbox" name="let" value="true" /> It may sense, do or reach what is marked above
        </label>
        <button type="submit" class="yes" disabled={@saving}>{if @saving,
          do: "Starting it again…",
          else: "Save and start it again"}</button>
        <span class="note">What it is working on is broken off.</span>
      </form>
      <div :if={@changes != [] and @wrong == [] and @may != :ok}>
        <p class="note">It cannot be saved here: {elem(@may, 1)}. Its text can go into its file.</p>
        <details id="text" phx-mounted={JS.ignore_attributes(["open"])}>
          <summary>The text</summary>
          <pre>{Design.text(@draft["environment"])}</pre>
        </details>
      </div>
      <p :if={@undo or @changes != []} class="buttons">
        <button :if={@undo} type="button" phx-click="undo">Undo</button>
        <button :if={@changes != []} type="button" phx-click="again">Back to what runs</button>
      </p>
    </section>
    """
  end

  defp many(1), do: "event"
  defp many(n), do: "#{n} events"

  defp effect(%{other: [], of: 1}), do: "The last event would go as it does now."
  defp effect(%{other: [], of: n}), do: "The last #{n} events would all go as they do now."

  defp effect(%{of: 1}), do: "The last event would go otherwise."

  defp effect(%{other: other, of: n}),
    do: "Of the last #{n} events #{length(other)} would go otherwise. They are listed first below."

  @whats %{
    setting: "",
    sense: "the source ",
    action: "the action ",
    level: "the level ",
    model: "the model's ",
    helper: "the helper ",
    skill: "the skill "
  }
  @hows %{added: "New", removed: "Gone", changed: "Changed"}

  defp change_words(%{what: :rule} = c), do: "#{@hows[c.how]}: the rule #{rule_words(c.is || c.was)}"
  defp change_words(%{what: :order, is: is}), do: "Changed: the order of the levels, now #{Enum.join(is, ", ")}"
  defp change_words(c), do: "#{@hows[c.how]}: #{@whats[c.what]}#{c.name}#{detail(c)}"

  defp detail(%{what: :sense, is: %{} = s}), do: " (#{Cascade.sense(s)})"
  defp detail(%{what: :action, is: %{} = a}), do: " (#{Cascade.does(a)})"
  defp detail(%{is: is}) when is_binary(is) or is_number(is) or is_boolean(is), do: " (#{cut(to_string(is), 120)})"
  defp detail(_), do: ""

  defp rule_words(%{"when" => _, "action" => action} = r),
    do: tried(fn -> "#{Conditions.words(r["when"])} → #{action}" end) || "that is not finished"

  defp rule_words(_), do: "that is not finished"

  ## One part

  attr :id, :any, required: true
  attr :draft, :map, required: true
  attr :map, :map, required: true
  attr :env, :any, required: true
  attr :known, :list, required: true, doc: "the skills that there are already, whose words are in their folders"

  defp part(%{id: nil} = assigns) do
    levels = for l <- assigns.draft["environment"]["levels"] || [], do: l["level"]
    assigns = assign(assigns, levels: levels)

    ~H"""
    <h2>Its parts</h2>
    <p class="note">Pick one, here or on the map, to change it.</p>
    <form
      :for={{what, title} <- [{"skill", "A skill"}, {"sense", "A source"}, {"action", "An action"}]}
      class="add"
      phx-submit="add"
      id={"add-#{what}"}
    >
      <input type="hidden" name="what" value={what} />
      <label>{title} <input type="text" name="name" placeholder="its name" autocomplete="off" /></label>
      <button type="submit">Add</button>
    </form>
    <p class="buttons">
      <button
        :for={l <- ~w(cache rules)}
        :if={l not in @levels}
        type="button"
        phx-click="add"
        phx-value-what="level"
        phx-value-level={l}
      >
        Add the level {l}
      </button>
    </p>
    <details id="all" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>All parts</summary>
      <div class="parts">
        <section>
          <button :for={p <- @map.parts} type="button" phx-click="part" phx-value-part={p.id}>{cut(p.title, 60)}</button>
        </section>
      </div>
    </details>
    """
  end

  defp part(%{id: id, draft: draft} = assigns) do
    # an answer of a rule is changed with its rule
    id = String.replace(id, ~r{(/rules/\d+)/action\z}, "\\1")
    value = with({:ok, value} <- Patch.get(draft, id), do: value, else: (_ -> nil))
    title = Enum.find_value(assigns.map.parts, &(&1.id == assigns.id && &1.title))

    assigns =
      assign(assigns,
        id: id,
        value: value,
        title: title,
        kind: kind(id, value),
        fields: fields(assigns.env, draft),
        actions: actions(draft)
      )

    ~H"""
    <.editor
      kind={@kind}
      id={@id}
      value={@value}
      title={@title}
      fields={@fields}
      actions={@actions}
      draft={@draft}
      known={@known}
    />
    <details
      :if={@value != nil}
      id={"json-#{:erlang.phash2(@id)}"}
      open={@kind in [:other, :sense, :action]}
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <summary>As JSON</summary>
      <form phx-submit="json">
        <input type="hidden" name="at" value={@id} />
        <textarea name="value" rows="12" aria-label={"#{@title}, as JSON"} spellcheck="false" phx-debounce="blur">{Design.text(@value)}</textarea>
        <button type="submit">Change it</button>
      </form>
    </details>
    """
  end

  # which form a part has
  defp kind("/environment/senses", _), do: :senses
  defp kind("/environment/actions", _), do: :actions
  defp kind("/environment/senses/" <> _, _), do: :sense
  defp kind("/environment/actions/" <> _, _), do: :action

  defp kind(id, value) do
    cond do
      id =~ ~r{/rules/\d+\z} -> :rule
      id =~ ~r{\A/environment/levels/\d+\z} -> :level
      id =~ ~r{\A/skills/[^/]+/triggers\z} and match?(%{"on" => %{"in" => [_ | _]}}, value) -> :triggers
      id =~ ~r{\A/skills/[^/]+/fast_path/tree} and is_map_key(value || %{}, "if") -> :if
      id =~ ~r{\A/skills/[^/]+/fast_path/tree} and is_map_key(value || %{}, "ask") -> :ask
      id =~ ~r{\A/skills/[^/]+/fast_path/tree} -> :answer
      true -> :other
    end
  end

  attr :kind, :atom, required: true
  attr :id, :string, required: true
  attr :value, :any, required: true
  attr :title, :string, required: true
  attr :fields, :list, required: true
  attr :actions, :list, required: true
  attr :draft, :map, required: true
  attr :known, :list, required: true

  defp editor(%{kind: :rule} = assigns) do
    ~H"""
    <h2>A rule</h2>
    <form phx-submit="set" id={"set-#{:erlang.phash2({@id, @value})}"}>
      <input type="hidden" name="at" value={@id} />
      <input type="hidden" name="kind" value="rule" />
      <.condition value={@value["when"]} fields={@fields} />
      <.answer_fields value={@value} actions={@actions} />
      <button type="submit" class="yes">Change it</button>
    </form>
    <p class="buttons">
      <button type="button" phx-click="move" phx-value-at={@id} phx-value-by="-1">Up</button>
      <button type="button" phx-click="move" phx-value-at={@id} phx-value-by="1">Down</button>
      <button type="button" phx-click="add" phx-value-what="rule" phx-value-at={@id}>Add one before it</button>
      <button type="button" phx-click="remove" phx-value-at={@id}>Take it out</button>
    </p>
    """
  end

  defp editor(%{kind: :if} = assigns) do
    ~H"""
    <h2>A question</h2>
    <form phx-submit="set" id={"set-#{:erlang.phash2({@id, @value["if"]})}"}>
      <input type="hidden" name="at" value={@id} />
      <input type="hidden" name="kind" value="if" />
      <.condition value={@value["if"]} fields={@fields} />
      <button type="submit" class="yes">Change it</button>
    </form>
    <p class="buttons">
      <button type="button" phx-click="ask first" phx-value-at={@id}>Ask something before it</button>
      <button type="button" phx-click="unask" phx-value-at={@id}>Take it out, go on as for no</button>
    </p>
    """
  end

  defp editor(%{kind: :ask} = assigns) do
    assigns =
      assign(assigns,
        contract: get_in(assigns.draft, ["skills", skill_of(assigns.id), "operators", assigns.value["ask"]])
      )

    ~H"""
    <h2>A question for an operator</h2>
    <p>{(@contract && @contract["question"]) || @value["ask"]}</p>
    <p class="note">
      It answers {Enum.join((@contract && @contract["output"]) || Map.keys(@value["then"]), " or ")}. When it is not sure, it goes on as for no.
    </p>
    <p class="buttons">
      <button type="button" phx-click="ask first" phx-value-at={@id}>Ask something before it</button>
      <button type="button" phx-click="unask" phx-value-at={@id}>Take it out, go on as for no</button>
    </p>
    """
  end

  defp editor(%{kind: :answer} = assigns) do
    ~H"""
    <h2>{if @value["abstain"], do: "It leaves it to the next level", else: "An answer"}</h2>
    <form phx-submit="set" id={"set-#{:erlang.phash2({@id, @value})}"}>
      <input type="hidden" name="at" value={@id} />
      <label class="tick">
        <input type="radio" name="kind" value="answer" checked={is_nil(@value["abstain"])} /> It answers
      </label>
      <.answer_fields value={@value} actions={@actions} />
      <label class="tick">
        <input type="radio" name="kind" value="abstain" checked={@value["abstain"] == true} /> It goes on to the next level
      </label>
      <button type="submit" class="yes">Change it</button>
    </form>
    <p class="buttons">
      <button type="button" phx-click="ask first" phx-value-at={@id}>Ask something before it</button>
    </p>
    """
  end

  defp editor(%{kind: :triggers} = assigns) do
    name = skill_of(assigns.id)

    assigns =
      assign(assigns,
        name: name,
        new?: name not in assigns.known,
        about: get_in(assigns.draft, ["skills", name, "about"]),
        at: Patch.pointer(["skills", name])
      )

    ~H"""
    <h2>{@name} <small>a skill</small></h2>
    <p>{@about}</p>
    <form :if={@new?} phx-submit="text" id={"about-#{@name}"}>
      <input type="hidden" name="at" value={@at <> "/about"} />
      <label>What it does and when it is used <textarea name="value" rows="2">{@about}</textarea></label>
      <button type="submit">Change it</button>
    </form>
    <form phx-submit="set" id={"set-#{:erlang.phash2({@id, @value})}"}>
      <input type="hidden" name="at" value={@id} />
      <input type="hidden" name="kind" value="triggers" />
      <label>It applies when
      <input type="text" name="field" value={@value["on"]["field"]} list="fields" autocomplete="off" /></label>
      <label>is one of
      <input
        type="text"
        name="values"
        value={Enum.map_join(@value["on"]["in"], ", ", &Conditions.shown/1)}
        autocomplete="off"
      /></label>
      <label>Priority <input type="number" name="priority" step="1" value={@value["priority"] || 0} /></label>
      <datalist id="fields"><option :for={f <- @fields} value={f}></option></datalist>
      <button type="submit" class="yes">Change it</button>
    </form>
    <p class="note">
      Of those that apply, the highest priority decides. More conditions, "when" and "unless", are changed as JSON.
    </p>
    <p class="buttons">
      <button type="button" phx-click="remove" phx-value-at={@at}>Take the skill out</button>
    </p>
    """
  end

  defp editor(%{kind: :level} = assigns) do
    ~H"""
    <h2>{@value["level"]}</h2>
    <p class="buttons">
      <button
        :if={@value["level"] == "rules"}
        type="button"
        phx-click="add"
        phx-value-what="rule"
        phx-value-at={@id <> "/rules/-"}
      >
        Add a rule at the end
      </button>
      <button :if={@value["level"] != "model"} type="button" phx-click="move" phx-value-at={@id} phx-value-by="-1">Up</button>
      <button :if={@value["level"] != "model"} type="button" phx-click="move" phx-value-at={@id} phx-value-by="1">Down</button>
      <button :if={@value["level"] != "skills"} type="button" phx-click="remove" phx-value-at={@id}>Take the level out</button>
    </p>
    """
  end

  defp editor(%{kind: kind} = assigns) when kind in [:sense, :action] do
    ~H"""
    <h2>{@title} <small>{if @kind == :sense, do: Cascade.sense(@value), else: Cascade.does(@value)}</small></h2>
    <p :if={is_binary(@value["about"])}>{@value["about"]}</p>
    <p class="buttons">
      <button type="button" phx-click="remove" phx-value-at={@id}>Take it out</button>
    </p>
    """
  end

  defp editor(assigns) do
    ~H"""
    <h2>{@title}</h2>
    """
  end

  # the skill that a part is of
  defp skill_of(id), do: id |> String.split("/") |> Enum.at(2)

  attr :value, :any, required: true
  attr :fields, :list, required: true

  defp condition(assigns) do
    rows = tried(fn -> Conditions.rows(assigns.value) end)
    empty = %{"field" => "", "op" => "eq", "value" => ""}
    assigns = assign(assigns, join: rows && elem(rows, 0), rows: rows && elem(rows, 1) ++ [empty])

    ~H"""
    <p :if={is_nil(@rows)}>
      {tried(fn -> Conditions.words(@value) end) || "It is not finished."}
      <span class="note">It has conditions within conditions, so it is changed as JSON.</span>
    </p>
    <fieldset :if={@rows} class="rows">
      <legend>
        When
        <select :if={length(@rows) > 2} name="join" aria-label="All of them or any">
          <option value="all" selected={@join == "all"}>all of these hold</option>
          <option value="any" selected={@join == "any"}>any of these holds</option>
        </select>
      </legend>
      <div :for={{r, i} <- Enum.with_index(@rows)} class="row">
        <input
          type="text"
          name={"rows[#{i}][field]"}
          value={r["field"]}
          list="fields"
          placeholder={if i == length(@rows) - 1, do: "one more field"}
          aria-label="Field"
          autocomplete="off"
        />
        <select name={"rows[#{i}][op]"} aria-label="How it is compared">
          <option :for={{op, said} <- Conditions.ops()} value={op} selected={op == r["op"]}>{said}</option>
        </select>
        <input type="text" name={"rows[#{i}][value]"} value={r["value"]} aria-label="With what" autocomplete="off" />
      </div>
      <datalist id="fields"><option :for={f <- @fields} value={f}></option></datalist>
    </fieldset>
    """
  end

  attr :value, :map, required: true
  attr :actions, :list, required: true

  defp answer_fields(assigns) do
    ~H"""
    <label>Then <input type="text" name="action" value={@value["action"]} list="actions" autocomplete="off" /></label>
    <label>How sure, %
    <input type="number" name="sure" min="0" max="100" step="any" value={percent(@value["confidence"])} /></label>
    <datalist id="actions"><option :for={a <- @actions} value={a}></option></datalist>
    """
  end

  defp percent(c) when is_number(c),
    do: c |> Kernel.*(100) |> Kernel./(1) |> Float.round(2) |> then(&if(&1 == trunc(&1), do: trunc(&1), else: &1))

  defp percent(_), do: 100

  defp actions(draft),
    do: draft["environment"]["actions"] |> then(&if(is_map(&1), do: Enum.sort(Map.keys(&1)), else: []))

  # what the events of all sources hold, by the path that a condition names it with
  defp fields(env, draft) do
    drafted =
      for {_, %{"types" => %{} = types}} <- draft["environment"]["senses"] |> then(&if(is_map(&1), do: &1, else: %{})),
          {_, %{} = t} <- types,
          do: t

    known = for {name, s} <- env.senses, name != "person", {_, t} <- s["types"], do: t
    own = for t <- known ++ drafted, is_map(t["data"]), f <- tried(fn -> Fields.of(t["data"]) end) || [], do: f.path
    if(Cascode.Environment.person?(env), do: ["text"], else: []) ++ ~w(type source subject) ++ Enum.uniq(Enum.sort(own))
  end

  ## What has happened

  attr :past, :list, required: true
  attr :compared, :any, required: true
  attr :follow, :any, required: true
  attr :draft, :map, required: true

  defp events(assigns) do
    other = if assigns.compared, do: Map.new(assigns.compared.other, &{&1.past["seq"], &1}), else: %{}
    {first, rest} = Enum.split_with(assigns.past, &is_map_key(other, &1["seq"]))

    rows =
      for p <- Enum.take(first ++ rest, @shown) do
        {p, tried(fn -> Design.trace(assigns.draft, p["input"], p["tried"] || []) end), other[p["seq"]]}
      end

    assigns = assign(assigns, rows: rows)

    ~H"""
    <section class="card" id="past">
      <h2>What has happened</h2>
      <p :if={@rows == []} class="note">Nothing yet.</p>
      <p :if={@rows != []} class="note">Pick one to see its way on the map.</p>
      <ol class="events">
        <li :for={{p, trace, other} <- @rows}>
          <button type="button" phx-click="follow" phx-value-seq={p["seq"]} aria-pressed={to_string(p["seq"] == @follow)}>
            <strong>{input_words(p["input"])}</strong>
            <span :if={other}><span class="tag was">{ended(other.now)}</span> now, then</span>
            <span class="tag">{ended(trace)}</span>
          </button>
        </li>
      </ol>
    </section>
    """
  end

  defp ended(nil), do: "cannot be told"

  defp ended(%{end: {:answer, action, sure}, by: by}),
    do: "#{by}: #{cut(action, 80)}#{if is_number(sure), do: " (#{round(sure * 100)}%)"}"

  defp ended(%{end: :model}), do: "the model is asked"
  defp ended(%{end: :none}), do: "no level knows"
  defp ended(%{end: {:unknown, what}}), do: "it would ask #{what}"

  defp input_words(%{"text" => text}) when is_binary(text), do: cut(text, 160)

  defp input_words(input) do
    data =
      if is_map(input["data"]),
        do: input["data"] |> Enum.sort() |> Enum.map_join(" · ", fn {k, v} -> "#{k} #{Conditions.shown(v)}" end)

    [input["type"], input["source"], input["subject"], data]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
    |> cut(200)
  end

  defp cut(text, n), do: if(String.length(text) > n, do: String.slice(text, 0, n) <> "…", else: text)
end
