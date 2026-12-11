-- =====================================================================
-- v56 — Administrador master (acesso a todas as empresas do Cangolo)
-- Rodar inteiro no SQL Editor do Supabase.
-- =====================================================================
alter table public.profiles add column if not exists is_master boolean not null default false;
alter table public.profiles add column if not exists home_org_id bigint references public.organizations(id);

-- Protege empresa e status de master. Também corrige uma brecha: antes, um usuário
-- conseguia trocar o próprio org_id e entrar em outra empresa.
create or replace function public.protect_profile_fields()
 returns trigger language plpgsql security definer set search_path to 'public' as $function$
begin
  if auth.uid() is not null then
    new.is_master := old.is_master;
    new.home_org_id := old.home_org_id;
    if new.org_id is distinct from old.org_id and coalesce(current_setting('app.troca_org', true), '') <> 'on' then
      new.org_id := old.org_id;
    end if;
  end if;
  if auth.uid() = new.id and coalesce(public.user_role(),'') <> 'admin' then
    new.role := old.role; new.department_id := old.department_id; new.active := old.active;
    new.gpp_acesso := old.gpp_acesso;
  end if;
  return new;
end $function$;

-- Lista de empresas (só para o master)
create or replace function public.master_orgs()
 returns table(id bigint, name text) language sql stable security definer set search_path to 'public' as $$
  select o.id, o.name from public.organizations o
  where exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_master and p.active)
  order by o.id;
$$;

-- Troca a empresa em que o master está trabalhando (sempre como administrador)
create or replace function public.master_trocar_org(p_org bigint)
 returns text language plpgsql security definer set search_path to 'public' as $$
declare v_nome text;
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and is_master and active) then
    raise exception 'Acesso restrito ao administrador master.'; end if;
  select name into v_nome from public.organizations where id = p_org;
  if v_nome is null then raise exception 'Empresa não encontrada.'; end if;
  perform set_config('app.troca_org', 'on', true);
  update public.profiles set org_id = p_org, role = 'admin' where id = auth.uid();
  return v_nome;
end $$;

revoke execute on function public.master_orgs(), public.master_trocar_org(bigint) from public, anon;
grant execute on function public.master_orgs(), public.master_trocar_org(bigint) to authenticated;

-- O master continua aparecendo para a equipe da Daexe enquanto acessa outra empresa
drop policy if exists sel_profiles on public.profiles;
create policy sel_profiles on public.profiles for select
  using (org_id = current_org() or (home_org_id is not null and home_org_id = current_org()));

-- Alberto Coelho (organiza@daexe.com.br) como administrador master, empresa de origem Daexe
update public.profiles set is_master = true, home_org_id = 1
where lower(email) = 'organiza@daexe.com.br';

select name, email, role, org_id, is_master, home_org_id from public.profiles where is_master;
