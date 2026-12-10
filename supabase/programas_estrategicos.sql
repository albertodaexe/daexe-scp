-- v55 — Gestão de Programas (aplicado via migração "programas_estrategicos" em 10/12/2026)
-- Programa = agrupamento de iniciativas (projetos) que atendem a um objetivo estratégico.
alter table public.departments add column if not exists sigla text;

create table if not exists public.programs (
  id bigint generated always as identity primary key,
  org_id bigint references public.organizations(id),
  name text not null,
  description text,
  objective_id bigint references public.objectives(id) on delete set null,
  ord integer default 0
);
create table if not exists public.program_initiatives (
  id bigint generated always as identity primary key,
  org_id bigint references public.organizations(id),
  program_id bigint not null references public.programs(id) on delete cascade,
  initiative_id bigint not null references public.initiatives(id) on delete cascade,
  interessados bigint[] not null default '{}',   -- departamentos interessados (aparecem entre parênteses no mapa)
  todos_deptos boolean not null default false,  -- "+ todos os deptos"
  ord integer default 0,
  unique (program_id, initiative_id)
);
create index if not exists program_initiatives_ini on public.program_initiatives(initiative_id);
create trigger trg_org_programs before insert on public.programs for each row execute function public.set_org_id();
create trigger trg_org_program_initiatives before insert on public.program_initiatives for each row execute function public.set_org_id();
alter table public.programs enable row level security;
alter table public.program_initiatives enable row level security;
create policy sel_programs on public.programs for select using (org_id = current_org());
create policy wr_programs on public.programs for all
  using (org_id = current_org() and user_role() = any (array['contributor','manager','admin']))
  with check (org_id = current_org() and user_role() = any (array['contributor','manager','admin']));
create policy sel_program_initiatives on public.program_initiatives for select using (org_id = current_org());
create policy wr_program_initiatives on public.program_initiatives for all
  using (org_id = current_org() and user_role() = any (array['contributor','manager','admin']))
  with check (org_id = current_org() and user_role() = any (array['contributor','manager','admin']));
grant select, insert, update, delete on public.programs, public.program_initiatives to authenticated;

-- Carga inicial da Daexe (org 1): siglas, 7 programas e os 20 projetos do mapa estratégico.
