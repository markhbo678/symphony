defmodule SymphonyElixir.GitHub.Mapper do
  @moduledoc false

  alias SymphonyElixir.Linear.Issue

  @type assignee_filter :: %{configured_assignee: String.t(), match_values: MapSet.t()} | nil

  @spec map_project_item(map(), keyword()) :: Issue.t() | nil
  def map_project_item(project_item, opts \\ []) when is_map(project_item) and is_list(opts) do
    issue = get_map_value(project_item, "content")
    build_issue(issue, project_item, opts)
  end

  @spec map_issue_node(map(), keyword()) :: Issue.t() | nil
  def map_issue_node(issue, opts \\ []) when is_map(issue) and is_list(opts) do
    project_item =
      issue
      |> issue_project_items()
      |> project_item_for_project(Keyword.get(opts, :project_number))

    build_issue(issue, project_item, opts)
  end

  @spec build_assignee_filter(String.t() | nil) :: assignee_filter()
  def build_assignee_filter(value) when is_binary(value) do
    case normalize_assignee_match_value(value) do
      nil -> nil
      normalized -> %{configured_assignee: value, match_values: MapSet.new([normalized])}
    end
  end

  def build_assignee_filter(_value), do: nil

  @spec project_item_for_project([map()], integer() | nil) :: map() | nil
  def project_item_for_project(project_items, project_number)
      when is_list(project_items) and is_integer(project_number) do
    Enum.find(project_items, fn project_item ->
      get_in(project_item, ["project", "number"]) == project_number
    end)
  end

  def project_item_for_project(_project_items, _project_number), do: nil

  @spec project_item_status(map() | nil) :: String.t() | nil
  def project_item_status(project_item) when is_map(project_item) do
    project_item
    |> get_map_value("fieldValueByName")
    |> get_string_value("name")
  end

  def project_item_status(_project_item), do: nil

  defp build_issue(issue, project_item, opts) when is_map(issue) do
    assignee_filter = Keyword.get(opts, :assignee_filter)

    %Issue{
      id: get_string_value(issue, "id"),
      identifier: issue_identifier(issue),
      title: get_string_value(issue, "title"),
      description: normalize_body(get_string_value(issue, "body")),
      priority: project_item_priority(project_item),
      state: project_item_status(project_item) || fallback_issue_state(issue, opts),
      branch_name: nil,
      url: get_string_value(issue, "url"),
      assignee_id: first_assignee_login(issue),
      blocked_by: extract_blockers(issue, opts),
      labels: extract_labels(issue),
      assigned_to_worker: assigned_to_worker?(issue_assignees(issue), assignee_filter),
      created_at: parse_datetime(get_string_value(issue, "createdAt")),
      updated_at: parse_datetime(get_string_value(issue, "updatedAt"))
    }
  end

  defp build_issue(_issue, _project_item, _opts), do: nil

  defp issue_identifier(issue) when is_map(issue) do
    owner = get_in(issue, ["repository", "owner", "login"])
    repo = get_in(issue, ["repository", "name"])

    case get_map_value(issue, "number") do
      number when is_integer(number) and is_binary(owner) and is_binary(repo) ->
        "#{owner}/#{repo}##{number}"

      number when is_integer(number) and is_binary(repo) ->
        "#{repo}##{number}"

      _ ->
        nil
    end
  end

  defp project_item_priority(project_item) when is_map(project_item) do
    project_item
    |> get_map_value("priorityField")
    |> parse_priority_value()
  end

  defp project_item_priority(_project_item), do: nil

  defp parse_priority_value(%{"number" => value}) when is_integer(value), do: normalize_priority_number(value)
  defp parse_priority_value(%{"number" => value}) when is_float(value), do: value |> round() |> normalize_priority_number()
  defp parse_priority_value(%{"name" => value}) when is_binary(value), do: normalize_priority_name(value)
  defp parse_priority_value(%{"text" => value}) when is_binary(value), do: normalize_priority_name(value)
  defp parse_priority_value(_value), do: nil

  defp normalize_priority_number(value) when value in 1..4, do: value
  defp normalize_priority_number(0), do: 1
  defp normalize_priority_number(_value), do: nil

  defp normalize_priority_name(value) when is_binary(value) do
    normalized =
      value
      |> String.trim()
      |> String.downcase()

    cond do
      normalized in ["p0", "urgent", "critical", "highest"] -> 1
      normalized in ["p1", "high"] -> 2
      normalized in ["p2", "medium", "normal"] -> 3
      normalized in ["p3", "p4", "low", "lowest"] -> 4
      true -> nil
    end
  end

  defp normalize_priority_name(_value), do: nil

  defp fallback_issue_state(issue, opts) when is_map(issue) do
    case get_string_value(issue, "state") do
      "CLOSED" ->
        Keyword.get(opts, :closed_state_fallback, "Closed")

      "OPEN" ->
        Keyword.get(opts, :open_state_fallback)

      other when is_binary(other) ->
        other

      _ ->
        nil
    end
  end

  defp extract_blockers(issue, opts) when is_map(issue) do
    project_number = Keyword.get(opts, :project_number)

    issue
    |> get_map_value("blockedBy")
    |> get_list_value("nodes")
    |> case do
      blockers when is_list(blockers) ->
        Enum.map(blockers, fn blocker ->
          blocker_state =
            blocker
            |> issue_project_items()
            |> project_item_for_project(project_number)
            |> project_item_status()
            |> case do
              nil -> fallback_issue_state(blocker, opts)
              state -> state
            end

          %{
            id: get_string_value(blocker, "id"),
            identifier: issue_identifier(blocker),
            state: blocker_state
          }
        end)

      _ ->
        []
    end
  end

  defp extract_blockers(_issue, _opts), do: []

  defp extract_labels(issue) when is_map(issue) do
    issue
    |> get_map_value("labels")
    |> get_list_value("nodes")
    |> case do
      labels when is_list(labels) ->
        labels
        |> Enum.map(&get_string_value(&1, "name"))
        |> Enum.reject(&is_nil/1)
        |> Enum.map(&String.downcase/1)

      _ ->
        []
    end
  end

  defp extract_labels(_issue), do: []

  defp issue_assignees(issue) when is_map(issue) do
    issue
    |> get_map_value("assignees")
    |> get_list_value("nodes")
    |> case do
      assignees when is_list(assignees) -> assignees
      _ -> []
    end
  end

  defp issue_assignees(_issue), do: []

  defp first_assignee_login(issue) when is_map(issue) do
    issue
    |> issue_assignees()
    |> List.first()
    |> get_string_value("login")
  end

  defp first_assignee_login(_issue), do: nil

  defp assigned_to_worker?(_assignees, nil), do: true

  defp assigned_to_worker?(assignees, %{match_values: match_values})
       when is_list(assignees) and is_struct(match_values, MapSet) do
    assignees
    |> Enum.map(&get_string_value(&1, "login"))
    |> Enum.map(&normalize_assignee_match_value/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.any?(&MapSet.member?(match_values, &1))
  end

  defp assigned_to_worker?(_assignees, _assignee_filter), do: false

  defp issue_project_items(issue) when is_map(issue) do
    issue
    |> get_map_value("projectItems")
    |> get_list_value("nodes")
    |> case do
      project_items when is_list(project_items) -> project_items
      _ -> []
    end
  end

  defp issue_project_items(_issue), do: []

  defp parse_datetime(nil), do: nil

  defp parse_datetime(raw) when is_binary(raw) do
    case DateTime.from_iso8601(raw) do
      {:ok, dt, _offset} -> dt
      _ -> nil
    end
  end

  defp parse_datetime(_raw), do: nil

  defp normalize_body(nil), do: nil

  defp normalize_body(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      _ -> value
    end
  end

  defp normalize_assignee_match_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> String.downcase(trimmed)
    end
  end

  defp normalize_assignee_match_value(_value), do: nil

  defp get_map_value(map, key) when is_map(map) and is_binary(key), do: Map.get(map, key)
  defp get_map_value(_map, _key), do: nil

  defp get_list_value(map, key) when is_map(map) and is_binary(key) do
    case get_map_value(map, key) do
      value when is_list(value) -> value
      _ -> nil
    end
  end

  defp get_list_value(_map, _key), do: nil

  defp get_string_value(map, key) when is_map(map) and is_binary(key) do
    case get_map_value(map, key) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> nil
          trimmed -> trimmed
        end

      value when is_integer(value) ->
        Integer.to_string(value)

      _ ->
        nil
    end
  end

  defp get_string_value(_map, _key), do: nil
end
