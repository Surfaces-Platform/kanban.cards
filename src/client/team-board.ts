import { objectPath } from "../object-urls";

interface TeamProject {
  id: string;
  name: string;
  columns: Array<{ id: string; name: string; position: number }>;
  cards: Array<{ id: string; title: string; columnId: string; position: number; nextAction: string }>;
}

export interface TeamView {
  team: string;
  teams: string[];
  projects: TeamProject[];
  loading: boolean;
  error: string;
}

export function teamPath(team: string): string {
  return `/?${new URLSearchParams({ team })}`;
}

export function teamFromUrl(url: URL): string | null {
  return url.pathname === "/" ? url.searchParams.get("team") : null;
}

export async function readTeam(view: TeamView, get: <T>(path: string) => Promise<T>): Promise<void> {
  if (!view.team) {
    const { teams } = await get<{ teams: string[] }>("/teams");
    view.teams = teams;
    return;
  }
  if (view.team === "." || view.team === ".." || view.team.includes("/")) throw new Error("Invalid team key.");
  const payload = await get<{ projects: TeamProject[] }>(`/teams/${encodeURIComponent(view.team)}`);
  view.projects = payload.projects;
}

export function renderTeamView(view: TeamView, escape: (s: string) => string): string {
  const header = `<div class="team-board-heading"><div>${view.team ? '<p class="eyebrow">Team board</p>' : ""}<h1 id="team-board-title" tabindex="-1">${escape(view.team || "Team boards")}</h1></div>
    <div class="jk-actions"><button class="jk-button" type="button" data-action="refresh-team-board" ${view.loading ? "disabled" : ""}>Refresh</button>
      <button class="jk-button" type="button" data-action="${view.team ? "show-team-boards" : "leave-team-board"}">${view.team ? "All teams" : "Back to project"}</button></div></div>`;
  const status = view.loading ? '<p role="status">Loading team boards…</p>' : view.error ? `<p role="alert">${escape(view.error)}</p>` : "";
  let content = "";
  if (view.team) {
    content = view.projects.map(project => {
      const lanes = project.columns.map(column => {
        const cards = project.cards.filter(card => card.columnId === column.id)
          .sort((left, right) => left.position - right.position);
        const tiles = cards.map(card => {
          const path = objectPath({ projectId: project.id, cardId: card.id });
          return `<a class="board-card jk-card team-card" id="team-card:${escape(path)}" data-team-navigation href="${escape(path)}"><span class="card-title">${escape(card.title)}</span>${card.nextAction ? `<span class="card-next-action">${escape(card.nextAction)}</span>` : ""}</a>`;
        }).join("");
        return `<section class="column jk-panel team-lane" aria-label="${escape(column.name)}"><header class="column-header"><h3>${escape(column.name)}</h3><span class="jk-count">${cards.length}</span></header><div class="card-list">${tiles}</div></section>`;
      }).join("");
      return `<section class="team-project" aria-label="${escape(project.name)}"><h2>${escape(project.name)}</h2><div class="team-lanes">${lanes}</div></section>`;
    }).join("");
  } else {
    content = view.teams.length ? `<ul class="team-list">${view.teams.map(team => `<li><a data-team-navigation href="${escape(teamPath(team))}">${escape(team)}</a></li>`).join("")}</ul>` : "";
  }
  if (!content && !view.loading && !view.error) content = view.team
    ? "<p>No active cards for this team.</p>"
    : "<p>No active cards have a team yet. Add a <code>team</code> key in a card’s Markdown frontmatter.</p>";
  return `<section class="team-board" aria-labelledby="team-board-title" aria-busy="${view.loading}">${header}${status}${content}</section>`;
}
