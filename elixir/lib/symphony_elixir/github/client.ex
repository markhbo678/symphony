defmodule SymphonyElixir.GitHub.Client do
  @moduledoc """
  Thin GitHub GraphQL client for polling candidate issues.
  """

  require Logger

  alias SymphonyElixir.Config
  alias SymphonyElixir.GitHub.Mapper
  alias SymphonyElixir.Linear.Issue

  @project_items_page_size 50
  @issue_id_batch_size 50
  @project_field_limit 50
  @blocker_limit 20
  @max_error_body_log_bytes 1_000

  @single_select_value_selection """
  ... on ProjectV2ItemFieldSingleSelectValue {
    name
    optionId
    field {
      ... on ProjectV2SingleSelectField {
        id
        name
      }
    }
  }
  """

  @priority_value_selection """
  ... on ProjectV2ItemFieldSingleSelectValue {
    name
    optionId
  }
  ... on ProjectV2ItemFieldNumberValue {
    number
  }
  ... on ProjectV2ItemFieldTextValue {
    text
  }
  """

  @issue_blocker_project_items_selection """
  projectItems(first: 20) {
    nodes {
      id
      project {
        number
      }
      fieldValueByName(name: $statusFieldName) {
        #{@single_select_value_selection}
      }
    }
  }
  """

  @issue_content_selection """
  ... on Issue {
    id
    number
    title
    body
    url
    state
    assignees(first: 10) {
      nodes {
        id
        login
      }
    }
    labels(first: 20) {
      nodes {
        name
      }
    }
    blockedBy(first: #{@blocker_limit}) {
      nodes {
        id
        number
        title
        url
        state
        repository {
          name
          owner {
            login
          }
        }
        #{@issue_blocker_project_items_selection}
      }
    }
    createdAt
    updatedAt
    repository {
      name
      url
      owner {
        login
      }
    }
  }
  """

  @project_fields_selection """
  fields(first: #{@project_field_limit}) {
    nodes {
      ... on ProjectV2SingleSelectField {
        id
        name
        options {
          id
          name
        }
      }
    }
  }
  """

  @project_items_selection """
  projectV2(number: $projectNumber) {
    id
    url
    #{@project_fields_selection}
    items(first: $first, after: $after) {
      nodes {
        id
        isArchived
        project {
          number
        }
        fieldValueByName(name: $statusFieldName) {
          #{@single_select_value_selection}
        }
        priorityField: fieldValueByName(name: $priorityFieldName) {
          #{@priority_value_selection}
        }
        content {
          #{@issue_content_selection}
        }
      }
      pageInfo {
        hasNextPage
        endCursor
      }
    }
  }
  """

  @project_items_query """
  query SymphonyGitHubProjectItems(
    $projectOwner: String!
    $projectNumber: Int!
    $statusFieldName: String!
    $priorityFieldName: String!
    $first: Int!
    $after: String
  ) {
    organizationOwner: organization(login: $projectOwner) {
      #{@project_items_selection}
    }
    userOwner: user(login: $projectOwner) {
      #{@project_items_selection}
    }
  }
  """

  @issue_project_items_selection """
  projectItems(first: 20) {
    nodes {
      id
      project {
        number
      }
      fieldValueByName(name: $statusFieldName) {
        #{@single_select_value_selection}
      }
      priorityField: fieldValueByName(name: $priorityFieldName) {
        #{@priority_value_selection}
      }
    }
  }
  """

  @issues_by_ids_query """
  query SymphonyGitHubIssuesById(
    $issueIds: [ID!]!
    $projectNumber: Int!
    $statusFieldName: String!
    $priorityFieldName: String!
  ) {
    nodes(ids: $issueIds) {
      ... on Issue {
        id
        number
        title
        body
        url
        state
        assignees(first: 10) {
          nodes {
            id
            login
          }
        }
        labels(first: 20) {
          nodes {
            name
          }
        }
        blockedBy(first: #{@blocker_limit}) {
          nodes {
            id
            number
            title
            url
            state
            repository {
              name
              owner {
                login
              }
            }
            #{@issue_blocker_project_items_selection}
          }
        }
        #{@issue_project_items_selection}
        createdAt
        updatedAt
        repository {
          name
          url
          owner {
            login
          }
        }
      }
    }
  }
  """

  @project_metadata_selection """
  projectV2(number: $projectNumber) {
    id
    url
    #{@project_fields_selection}
  }
  """

  @project_metadata_query """
  query SymphonyGitHubProjectMetadata($projectOwner: String!, $projectNumber: Int!) {
    organizationOwner: organization(login: $projectOwner) {
      #{@project_metadata_selection}
    }
    userOwner: user(login: $projectOwner) {
      #{@project_metadata_selection}
    }
  }
  """

  @viewer_query """
  query SymphonyGitHubViewer {
    viewer {
      id
      login
    }
  }
  """

  @add_comment_mutation """
  mutation SymphonyGitHubAddComment($issueId: ID!, $body: String!) {
    addComment(input: {subjectId: $issueId, body: $body}) {
      subject {
        id
      }
    }
  }
  """

  @update_project_status_mutation """
  mutation SymphonyGitHubUpdateProjectStatus(
    $projectId: ID!
    $itemId: ID!
    $fieldId: ID!
    $optionId: String!
  ) {
    updateProjectV2ItemFieldValue(
      input: {
        projectId: $projectId
        itemId: $itemId
        fieldId: $fieldId
        value: {singleSelectOptionId: $optionId}
      }
    ) {
      projectV2Item {
        id
      }
    }
  }
  """

  @close_issue_mutation """
  mutation SymphonyGitHubCloseIssue($issueId: ID!) {
    closeIssue(input: {issueId: $issueId}) {
      issue {
        id
      }
    }
  }
  """

  @reopen_issue_mutation """
  mutation SymphonyGitHubReopenIssue($issueId: ID!) {
    reopenIssue(input: {issueId: $issueId}) {
      issue {
        id
      }
    }
  }
  """

  @spec fetch_candidate_issues() :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_candidate_issues do
    do_fetch_candidate_issues(&graphql/3)
  end

  @doc false
  @spec fetch_candidate_issues_for_test((String.t(), map(), keyword() -> {:ok, map()} | {:error, term()})) ::
          {:ok, [Issue.t()]} | {:error, term()}
  def fetch_candidate_issues_for_test(graphql_fun)
      when is_function(graphql_fun, 3) do
    do_fetch_candidate_issues(graphql_fun)
  end

  @spec fetch_issues_by_states([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issues_by_states(state_names) when is_list(state_names) do
    do_fetch_issues_by_states(state_names, &graphql/3)
  end

  @doc false
  @spec fetch_issues_by_states_for_test(
          [String.t()],
          (String.t(), map(), keyword() -> {:ok, map()} | {:error, term()})
        ) ::
          {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issues_by_states_for_test(state_names, graphql_fun)
      when is_list(state_names) and is_function(graphql_fun, 3) do
    do_fetch_issues_by_states(state_names, graphql_fun)
  end

  @spec fetch_issue_states_by_ids([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issue_states_by_ids(issue_ids) when is_list(issue_ids) do
    do_fetch_issue_states_by_ids(issue_ids, &graphql/3)
  end

  @doc false
  @spec fetch_issue_states_by_ids_for_test(
          [String.t()],
          (String.t(), map(), keyword() -> {:ok, map()} | {:error, term()})
        ) ::
          {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issue_states_by_ids_for_test(issue_ids, graphql_fun)
      when is_list(issue_ids) and is_function(graphql_fun, 3) do
    do_fetch_issue_states_by_ids(issue_ids, graphql_fun)
  end

  @spec create_comment(String.t(), String.t()) :: :ok | {:error, term()}
  def create_comment(issue_id, body) when is_binary(issue_id) and is_binary(body) do
    with :ok <- ensure_tracker_settings(Config.settings!().tracker),
         {:ok, response} <-
           graphql_success_body(
             &graphql/3,
             @add_comment_mutation,
             %{issueId: issue_id, body: body}
           ),
         subject_id when is_binary(subject_id) <- get_in(response, ["data", "addComment", "subject", "id"]) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :github_comment_create_failed}
    end
  end

  @spec update_issue_state(String.t(), String.t()) :: :ok | {:error, term()}
  def update_issue_state(issue_id, state_name)
      when is_binary(issue_id) and is_binary(state_name) do
    do_update_issue_state(issue_id, state_name, &graphql/3)
  end

  @doc false
  @spec update_issue_state_for_test(
          String.t(),
          String.t(),
          (String.t(), map(), keyword() -> {:ok, map()} | {:error, term()})
        ) ::
          :ok | {:error, term()}
  def update_issue_state_for_test(issue_id, state_name, graphql_fun)
      when is_binary(issue_id) and is_binary(state_name) and is_function(graphql_fun, 3) do
    do_update_issue_state(issue_id, state_name, graphql_fun)
  end

  @spec graphql(String.t(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  def graphql(query, variables \\ %{}, opts \\ [])
      when is_binary(query) and is_map(variables) and is_list(opts) do
    payload = build_graphql_payload(query, variables)
    request_fun = Keyword.get(opts, :request_fun, &post_graphql_request/2)

    with {:ok, headers} <- graphql_headers(),
         {:ok, %{status: 200, body: body}} <- request_fun.(payload, headers) do
      {:ok, body}
    else
      {:ok, response} ->
        Logger.error(
          "GitHub GraphQL request failed status=#{response.status}" <>
            github_error_context(payload, response)
        )

        {:error, {:github_api_status, response.status}}

      {:error, reason} ->
        Logger.error("GitHub GraphQL request failed: #{inspect(reason)}")
        {:error, {:github_api_request, reason}}
    end
  end

  @spec repo_html_url() :: String.t() | nil
  def repo_html_url do
    tracker = Config.settings!().tracker

    if is_binary(tracker.web_url) and is_binary(tracker.owner) and is_binary(tracker.repo) do
      "#{String.trim_trailing(tracker.web_url, "/")}/#{tracker.owner}/#{tracker.repo}/issues"
    else
      nil
    end
  end

  defp do_fetch_candidate_issues(graphql_fun) do
    tracker = Config.settings!().tracker

    with :ok <- ensure_tracker_settings(tracker),
         {:ok, assignee_filter} <- routing_assignee_filter(graphql_fun),
         {:ok, project_context, project_items} <- fetch_all_project_items(graphql_fun),
         {:ok, issues} <- map_project_items(project_context, project_items, tracker.active_states, assignee_filter) do
      {:ok, issues}
    end
  end

  defp do_fetch_issues_by_states(state_names, graphql_fun) do
    tracker = Config.settings!().tracker

    normalized_states = normalize_states(state_names)

    case normalized_states do
      [] ->
        {:ok, []}

      _ ->
        with :ok <- ensure_tracker_settings(tracker),
             {:ok, project_context, project_items} <- fetch_all_project_items(graphql_fun),
             {:ok, issues} <- map_project_items(project_context, project_items, normalized_states, nil) do
          {:ok, issues}
        end
    end
  end

  defp do_fetch_issue_states_by_ids(issue_ids, graphql_fun) do
    tracker = Config.settings!().tracker

    ids =
      issue_ids
      |> Enum.map(&to_string/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    case ids do
      [] ->
        {:ok, []}

      _ ->
        with :ok <- ensure_tracker_settings(tracker),
             {:ok, assignee_filter} <- routing_assignee_filter(graphql_fun),
             {:ok, issues} <- fetch_issues_by_ids(ids, assignee_filter, graphql_fun) do
          {:ok, issues}
        end
    end
  end

  defp do_update_issue_state(issue_id, state_name, graphql_fun) do
    tracker = Config.settings!().tracker

    with :ok <- ensure_tracker_settings(tracker),
         {:ok, project_context} <- fetch_project_context(graphql_fun),
         {:ok, issue_context} <- fetch_issue_context(issue_id, graphql_fun),
         {:ok, option_id} <- resolve_status_option_id(project_context, state_name),
         {:ok, _response} <-
           graphql_success_body(
             graphql_fun,
             @update_project_status_mutation,
             %{
               projectId: project_context.id,
               itemId: issue_context.item_id,
               fieldId: project_context.status_field_id,
               optionId: option_id
             }
           ),
         :ok <- sync_issue_open_state(issue_id, issue_context.issue_state, state_name, graphql_fun) do
      :ok
    end
  end

  defp fetch_all_project_items(graphql_fun) do
    fetch_project_items_page(nil, [], nil, graphql_fun)
  end

  defp fetch_project_items_page(after_cursor, acc_items, project_context, graphql_fun) do
    tracker = Config.settings!().tracker

    with {:ok, body} <-
           graphql_success_body(
             graphql_fun,
             @project_items_query,
             %{
               projectOwner: tracker.project_owner,
               projectNumber: tracker.project_number,
               statusFieldName: tracker.status_field_name,
               priorityFieldName: tracker.priority_field_name,
               first: @project_items_page_size,
               after: after_cursor
             }
           ),
         {:ok, project} <- extract_project(body),
         {:ok, next_project_context} <- project_context || build_project_context(project),
         {:ok, project_items, page_info} <- decode_project_items(project) do
      updated_items = acc_items ++ project_items

      case next_page_cursor(page_info) do
        {:ok, next_cursor} ->
          fetch_project_items_page(next_cursor, updated_items, next_project_context, graphql_fun)

        :done ->
          {:ok, next_project_context, updated_items}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp fetch_project_context(graphql_fun) do
    tracker = Config.settings!().tracker

    with {:ok, body} <-
           graphql_success_body(
             graphql_fun,
             @project_metadata_query,
             %{projectOwner: tracker.project_owner, projectNumber: tracker.project_number}
           ),
         {:ok, project} <- extract_project(body),
         {:ok, project_context} <- build_project_context(project) do
      {:ok, project_context}
    end
  end

  defp fetch_issue_context(issue_id, graphql_fun) do
    tracker = Config.settings!().tracker

    with {:ok, body} <-
           graphql_success_body(
             graphql_fun,
             @issues_by_ids_query,
             %{
               issueIds: [issue_id],
               projectNumber: tracker.project_number,
               statusFieldName: tracker.status_field_name,
               priorityFieldName: tracker.priority_field_name
             }
           ),
         {:ok, nodes} <- decode_issue_nodes(body),
         issue when is_map(issue) <- List.first(nodes),
         project_item when is_map(project_item) <-
           issue
           |> get_map_value("projectItems")
           |> get_list_value("nodes")
           |> Mapper.project_item_for_project(tracker.project_number) do
      {:ok,
       %{
         item_id: get_string_value(project_item, "id"),
         issue_state: get_string_value(issue, "state")
       }}
    else
      {:error, reason} -> {:error, reason}
      nil -> {:error, :missing_github_project_item}
      _ -> {:error, :missing_github_issue}
    end
  end

  defp fetch_issues_by_ids(ids, assignee_filter, graphql_fun) do
    tracker = Config.settings!().tracker

    ids
    |> Enum.chunk_every(@issue_id_batch_size)
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, acc} ->
      case graphql_success_body(
             graphql_fun,
             @issues_by_ids_query,
             %{
               issueIds: chunk,
               projectNumber: tracker.project_number,
               statusFieldName: tracker.status_field_name,
               priorityFieldName: tracker.priority_field_name
             }
           ) do
        {:ok, body} ->
          with {:ok, nodes} <- decode_issue_nodes(body) do
            issues =
              nodes
              |> Enum.map(fn issue ->
                Mapper.map_issue_node(issue,
                  project_number: tracker.project_number,
                  assignee_filter: assignee_filter,
                  closed_state_fallback: List.first(tracker.terminal_states)
                )
              end)
              |> Enum.reject(&is_nil/1)

            {:cont, {:ok, acc ++ issues}}
          else
            {:error, reason} -> {:halt, {:error, reason}}
          end

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, issues} ->
        {:ok, sort_issues_by_requested_ids(issues, ids)}

      error ->
        error
    end
  end

  defp map_project_items(project_context, project_items, state_names, assignee_filter)
       when is_map(project_context) and is_list(project_items) do
    state_set = MapSet.new(Enum.map(normalize_states(state_names), &normalize_issue_state/1))

    issues =
      project_items
      |> Enum.reject(&(get_map_value(&1, "isArchived") == true))
      |> Enum.map(fn item ->
        Mapper.map_project_item(item,
          project_number: project_context.number,
          assignee_filter: assignee_filter,
          closed_state_fallback: List.first(Config.settings!().tracker.terminal_states)
        )
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.filter(fn issue ->
        matches_repo?(issue.url) and
          is_binary(issue.state) and MapSet.member?(state_set, normalize_issue_state(issue.state))
      end)

    {:ok, issues}
  end

  defp extract_project(%{"data" => data}) when is_map(data) do
    project =
      get_in(data, ["organizationOwner", "projectV2"]) ||
        get_in(data, ["userOwner", "projectV2"])

    case project do
      %{} -> {:ok, project}
      _ -> {:error, :missing_github_project}
    end
  end

  defp extract_project(_body), do: {:error, :github_unknown_payload}

  defp build_project_context(project) when is_map(project) do
    tracker = Config.settings!().tracker

    with status_field when is_map(status_field) <-
           find_single_select_field(project, tracker.status_field_name) do
      {:ok,
       %{
         id: get_string_value(project, "id"),
         number: tracker.project_number,
         url: get_string_value(project, "url"),
         status_field_id: get_string_value(status_field, "id"),
         status_options: status_options_by_name(status_field)
       }}
    else
      _ -> {:error, :missing_github_status_field}
    end
  end

  defp build_project_context(_project), do: {:error, :missing_github_project}

  defp find_single_select_field(project, field_name) when is_map(project) and is_binary(field_name) do
    project
    |> get_map_value("fields")
    |> get_list_value("nodes")
    |> case do
      fields when is_list(fields) ->
        Enum.find(fields, fn field ->
          get_string_value(field, "name") == field_name
        end)

      _ ->
        nil
    end
  end

  defp status_options_by_name(field) when is_map(field) do
    field
    |> get_list_value("options")
    |> case do
      options when is_list(options) ->
        Map.new(options, fn option ->
          {normalize_issue_state(get_string_value(option, "name")), get_string_value(option, "id")}
        end)

      _ ->
        %{}
    end
  end

  defp decode_project_items(project) when is_map(project) do
    case get_map_value(project, "items") do
      %{"nodes" => nodes, "pageInfo" => %{"hasNextPage" => has_next_page, "endCursor" => end_cursor}}
      when is_list(nodes) ->
        {:ok, nodes, %{has_next_page: has_next_page == true, end_cursor: end_cursor}}

      _ ->
        {:error, :github_unknown_payload}
    end
  end

  defp decode_issue_nodes(%{"data" => %{"nodes" => nodes}}) when is_list(nodes) do
    {:ok, Enum.filter(nodes, &is_map/1)}
  end

  defp decode_issue_nodes(_body), do: {:error, :github_unknown_payload}

  defp next_page_cursor(%{has_next_page: true, end_cursor: end_cursor})
       when is_binary(end_cursor) and byte_size(end_cursor) > 0 do
    {:ok, end_cursor}
  end

  defp next_page_cursor(%{has_next_page: true}), do: {:error, :github_missing_end_cursor}
  defp next_page_cursor(_page_info), do: :done

  defp resolve_status_option_id(project_context, state_name)
       when is_map(project_context) and is_binary(state_name) do
    state_name
    |> normalize_issue_state()
    |> then(&Map.get(project_context.status_options, &1))
    |> case do
      option_id when is_binary(option_id) -> {:ok, option_id}
      _ -> {:error, :github_state_not_found}
    end
  end

  defp sync_issue_open_state(issue_id, issue_state, state_name, graphql_fun) do
    if terminal_state?(state_name) do
      case issue_state do
        "CLOSED" ->
          :ok

        _ ->
          with {:ok, _response} <-
                 graphql_success_body(
                   graphql_fun,
                   @close_issue_mutation,
                   %{issueId: issue_id}
                 ) do
            :ok
          end
      end
    else
      case issue_state do
        "CLOSED" ->
          with {:ok, _response} <-
                 graphql_success_body(
                   graphql_fun,
                   @reopen_issue_mutation,
                   %{issueId: issue_id}
                 ) do
            :ok
          end

        _ ->
          :ok
      end
    end
  end

  defp terminal_state?(state_name) when is_binary(state_name) do
    normalized_state = normalize_issue_state(state_name)

    Config.settings!().tracker.terminal_states
    |> Enum.any?(fn terminal_state -> normalize_issue_state(terminal_state) == normalized_state end)
  end

  defp routing_assignee_filter(graphql_fun) do
    case Config.settings!().tracker.assignee do
      nil ->
        {:ok, nil}

      assignee ->
        build_assignee_filter(assignee, graphql_fun)
    end
  end

  defp build_assignee_filter("me", graphql_fun), do: resolve_viewer_assignee_filter(graphql_fun)

  defp build_assignee_filter(value, _graphql_fun) when is_binary(value) do
    {:ok, Mapper.build_assignee_filter(value)}
  end

  defp build_assignee_filter(_value, _graphql_fun), do: {:ok, nil}

  defp resolve_viewer_assignee_filter(graphql_fun) do
    with {:ok, body} <- graphql_success_body(graphql_fun, @viewer_query, %{}),
         viewer_login when is_binary(viewer_login) <- get_in(body, ["data", "viewer", "login"]),
         filter when is_map(filter) <- Mapper.build_assignee_filter(viewer_login) do
      {:ok, filter}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :missing_github_viewer_identity}
    end
  end

  defp graphql_success_body(graphql_fun, query, variables)
       when is_function(graphql_fun, 3) and is_binary(query) and is_map(variables) do
    with {:ok, body} <- graphql_fun.(query, variables, []),
         :ok <- ensure_graphql_success(body) do
      {:ok, body}
    end
  end

  defp ensure_graphql_success(%{"errors" => errors})
       when is_list(errors) and errors != [] do
    {:error, {:github_graphql_errors, errors}}
  end

  defp ensure_graphql_success(%{"data" => data}) when is_map(data), do: :ok
  defp ensure_graphql_success(_body), do: {:error, :github_unknown_payload}

  defp ensure_tracker_settings(tracker) do
    cond do
      not is_binary(tracker.token) -> {:error, :missing_github_token}
      not is_binary(tracker.owner) -> {:error, :missing_github_owner}
      not is_binary(tracker.repo) -> {:error, :missing_github_repo}
      not is_integer(tracker.project_number) -> {:error, :missing_github_project_number}
      true -> :ok
    end
  end

  defp matches_repo?(issue_url) when is_binary(issue_url) do
    tracker = Config.settings!().tracker
    repo_path = "/#{tracker.owner}/#{tracker.repo}/issues/"
    String.contains?(issue_url, repo_path)
  end

  defp matches_repo?(_issue_url), do: false

  defp sort_issues_by_requested_ids(issues, requested_ids) do
    issue_map = Map.new(issues, fn issue -> {issue.id, issue} end)

    requested_ids
    |> Enum.map(&Map.get(issue_map, &1))
    |> Enum.reject(&is_nil/1)
  end

  defp normalize_states(state_names) when is_list(state_names) do
    state_names
    |> Enum.map(&to_string/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp normalize_issue_state(state_name) when is_binary(state_name) do
    state_name
    |> String.trim()
    |> String.downcase()
  end

  defp build_graphql_payload(query, variables) do
    %{
      query: query,
      variables: variables
    }
  end

  defp graphql_headers do
    case Config.settings!().tracker.token do
      nil ->
        {:error, :missing_github_token}

      token ->
        {:ok,
         [
           {"Authorization", "Bearer #{token}"},
           {"Content-Type", "application/json"},
           {"Accept", "application/vnd.github+json"}
         ]}
    end
  end

  defp post_graphql_request(payload, headers) do
    Req.post(Config.settings!().tracker.endpoint,
      headers: headers,
      json: payload,
      connect_options: [timeout: 30_000]
    )
  end

  defp github_error_context(payload, %{body: body}) do
    context = " payload=#{inspect(payload, limit: 10, printable_limit: 200)}"

    case body do
      nil -> context
      _ -> context <> " body=" <> summarize_error_body(body)
    end
  end

  defp summarize_error_body(body) when is_binary(body) do
    body
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> truncate_error_body()
    |> inspect()
  end

  defp summarize_error_body(body) do
    body
    |> inspect(limit: 20, printable_limit: @max_error_body_log_bytes)
    |> truncate_error_body()
  end

  defp truncate_error_body(body) when is_binary(body) do
    if byte_size(body) > @max_error_body_log_bytes do
      binary_part(body, 0, @max_error_body_log_bytes) <> "...<truncated>"
    else
      body
    end
  end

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

      _ ->
        nil
    end
  end

  defp get_string_value(_map, _key), do: nil
end
