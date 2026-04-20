defmodule SymphonyElixir.GitHubTest do
  use SymphonyElixir.TestSupport

  test "github mapper normalizes project items, blockers, and assignee routing" do
    item =
      github_project_item(
        github_issue(
          "ISSUE_1",
          42,
          "Implement feature",
          "Todo",
          "https://github.com/acme/symphony/issues/42",
          blocked_by: [
            github_blocker(
              "ISSUE_2",
              7,
              "CLOSED",
              "https://github.com/acme/symphony/issues/7",
              "Done"
            )
          ],
          assignees: [%{"id" => "USER_1", "login" => "dev-user"}],
          labels: ["Enhancement"],
          body: "Feature body"
        ),
        "Todo",
        "High"
      )

    issue =
      GitHubMapper.map_project_item(item,
        project_number: 7,
        assignee_filter: GitHubMapper.build_assignee_filter("dev-user"),
        closed_state_fallback: "Done"
      )

    assert issue.id == "ISSUE_1"
    assert issue.identifier == "acme/symphony#42"
    assert issue.title == "Implement feature"
    assert issue.description == "Feature body"
    assert issue.priority == 2
    assert issue.state == "Todo"
    assert issue.branch_name == nil
    assert issue.url == "https://github.com/acme/symphony/issues/42"
    assert issue.assignee_id == "dev-user"
    assert issue.labels == ["enhancement"]
    assert issue.assigned_to_worker == true

    assert issue.blocked_by == [
             %{
               id: "ISSUE_2",
               identifier: "acme/symphony#7",
               state: "Done"
             }
           ]
  end

  test "fetch_candidate_issues_for_test filters by configured states and repository" do
    write_workflow_file!(Workflow.workflow_file_path(),
      tracker_kind: "github",
      tracker_endpoint: "https://api.github.com/graphql",
      tracker_token: "token",
      tracker_owner: "acme",
      tracker_repo: "symphony",
      tracker_project_owner: "acme",
      tracker_project_number: 7,
      tracker_status_field_name: "Status",
      tracker_priority_field_name: "Priority",
      tracker_active_states: ["Todo", "In Progress"],
      tracker_terminal_states: ["Done"]
    )

    test_pid = self()

    graphql_fun = fn query, variables, _opts ->
      send(test_pid, {:github_graphql_called, query, variables})

      {:ok,
       %{
         "data" => %{
           "organizationOwner" => %{
             "projectV2" => %{
               "id" => "PROJECT_1",
               "url" => "https://github.com/orgs/acme/projects/7",
               "fields" => %{
                 "nodes" => [
                   %{
                     "id" => "FIELD_STATUS",
                     "name" => "Status",
                     "options" => [
                       %{"id" => "OPT_TODO", "name" => "Todo"},
                       %{"id" => "OPT_PROGRESS", "name" => "In Progress"},
                       %{"id" => "OPT_DONE", "name" => "Done"}
                     ]
                   }
                 ]
               },
               "items" => %{
                 "nodes" => [
                   github_project_item(
                     github_issue(
                       "ISSUE_1",
                       1,
                       "Todo issue",
                       "OPEN",
                       "https://github.com/acme/symphony/issues/1"
                     ),
                     "Todo",
                     "High"
                   ),
                   github_project_item(
                     github_issue(
                       "ISSUE_2",
                       2,
                       "Done issue",
                       "CLOSED",
                       "https://github.com/acme/symphony/issues/2"
                     ),
                     "Done",
                     "Low"
                   ),
                   github_project_item(
                     github_issue(
                       "ISSUE_3",
                       3,
                       "Other repo issue",
                       "OPEN",
                       "https://github.com/acme/other/issues/3",
                       repo: "other"
                     ),
                     "Todo",
                     "High"
                   )
                 ],
                 "pageInfo" => %{"hasNextPage" => false, "endCursor" => nil}
               }
             }
           },
           "userOwner" => nil
         }
       }}
    end

    assert {:ok, [issue]} = GitHubClient.fetch_candidate_issues_for_test(graphql_fun)
    assert issue.identifier == "acme/symphony#1"
    assert issue.state == "Todo"
    assert issue.priority == 2

    assert_received {:github_graphql_called, query, variables}
    assert query =~ "projectV2"
    assert variables[:projectNumber] == 7
  end

  test "update_issue_state_for_test updates project status and closes terminal issues" do
    write_workflow_file!(Workflow.workflow_file_path(),
      tracker_kind: "github",
      tracker_endpoint: "https://api.github.com/graphql",
      tracker_token: "token",
      tracker_owner: "acme",
      tracker_repo: "symphony",
      tracker_project_owner: "acme",
      tracker_project_number: 7,
      tracker_status_field_name: "Status",
      tracker_priority_field_name: "Priority",
      tracker_active_states: ["Todo", "In Progress"],
      tracker_terminal_states: ["Done"]
    )

    test_pid = self()

    responses = [
      {:ok,
       %{
         "data" => %{
           "organizationOwner" => %{
             "projectV2" => %{
               "id" => "PROJECT_1",
               "url" => "https://github.com/orgs/acme/projects/7",
               "fields" => %{
                 "nodes" => [
                   %{
                     "id" => "FIELD_STATUS",
                     "name" => "Status",
                     "options" => [
                       %{"id" => "OPT_TODO", "name" => "Todo"},
                       %{"id" => "OPT_DONE", "name" => "Done"}
                     ]
                   }
                 ]
               }
             }
           },
           "userOwner" => nil
         }
       }},
      {:ok,
       %{
         "data" => %{
           "nodes" => [
             %{
               "id" => "ISSUE_1",
               "state" => "OPEN",
               "projectItems" => %{
                 "nodes" => [
                   %{
                     "id" => "ITEM_1",
                     "project" => %{"number" => 7},
                     "fieldValueByName" => %{
                       "name" => "Todo",
                       "optionId" => "OPT_TODO",
                       "field" => %{"id" => "FIELD_STATUS", "name" => "Status"}
                     },
                     "priorityField" => nil
                   }
                 ]
               }
             }
           ]
         }
       }},
      {:ok, %{"data" => %{"updateProjectV2ItemFieldValue" => %{"projectV2Item" => %{"id" => "ITEM_1"}}}}},
      {:ok, %{"data" => %{"closeIssue" => %{"issue" => %{"id" => "ISSUE_1"}}}}}
    ]

    Process.put({__MODULE__, :github_results}, responses)

    graphql_fun = fn query, variables, _opts ->
      send(test_pid, {:github_graphql_called, query, variables})

      case Process.get({__MODULE__, :github_results}) do
        [result | rest] ->
          Process.put({__MODULE__, :github_results}, rest)
          result

        _ ->
          flunk("unexpected github graphql call")
      end
    end

    assert :ok = GitHubClient.update_issue_state_for_test("ISSUE_1", "Done", graphql_fun)

    assert_receive {:github_graphql_called, metadata_query, %{projectNumber: 7}}
    assert metadata_query =~ "projectV2"

    assert_receive {:github_graphql_called, issue_query, %{issueIds: ["ISSUE_1"]}}
    assert issue_query =~ "nodes(ids:"

    assert_receive {:github_graphql_called, update_query,
                    %{
                      fieldId: "FIELD_STATUS",
                      itemId: "ITEM_1",
                      optionId: "OPT_DONE",
                      projectId: "PROJECT_1"
                    }}
    assert update_query =~ "updateProjectV2ItemFieldValue"

    assert_receive {:github_graphql_called, close_query, %{issueId: "ISSUE_1"}}
    assert close_query =~ "closeIssue"
  end

  defp github_project_item(issue, status_name, priority_name) do
    %{
      "id" => "ITEM_#{issue["number"]}",
      "isArchived" => false,
      "project" => %{"number" => 7},
      "fieldValueByName" => %{
        "name" => status_name,
        "optionId" => "OPT_#{String.upcase(String.replace(status_name, " ", "_"))}",
        "field" => %{"id" => "FIELD_STATUS", "name" => "Status"}
      },
      "priorityField" => priority_name && %{"name" => priority_name},
      "content" => issue
    }
  end

  defp github_issue(id, number, title, state, url, opts \\ []) do
    repo = Keyword.get(opts, :repo, "symphony")
    owner = Keyword.get(opts, :owner, "acme")

    %{
      "id" => id,
      "number" => number,
      "title" => title,
      "body" => Keyword.get(opts, :body, ""),
      "url" => url,
      "state" => state,
      "assignees" => %{"nodes" => Keyword.get(opts, :assignees, [])},
      "labels" => %{
        "nodes" =>
          Keyword.get(opts, :labels, [])
          |> Enum.map(&%{"name" => &1})
      },
      "blockedBy" => %{"nodes" => Keyword.get(opts, :blocked_by, [])},
      "createdAt" => "2026-04-10T12:00:00Z",
      "updatedAt" => "2026-04-10T13:00:00Z",
      "repository" => %{
        "name" => repo,
        "url" => "https://github.com/#{owner}/#{repo}",
        "owner" => %{"login" => owner}
      }
    }
  end

  defp github_blocker(id, number, issue_state, url, project_status) do
    %{
      "id" => id,
      "number" => number,
      "title" => "Blocking issue #{number}",
      "url" => url,
      "state" => issue_state,
      "repository" => %{
        "name" => "symphony",
        "owner" => %{"login" => "acme"}
      },
      "projectItems" => %{
        "nodes" => [
          %{
            "id" => "BLOCKER_ITEM_#{number}",
            "project" => %{"number" => 7},
            "fieldValueByName" => %{
              "name" => project_status,
              "optionId" => "OPT_#{String.upcase(project_status)}",
              "field" => %{"id" => "FIELD_STATUS", "name" => "Status"}
            }
          }
        ]
      }
    }
  end
end
