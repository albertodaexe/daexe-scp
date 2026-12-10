-- =====================================================================
-- gpp_11 — Pesos das competências na Avaliação de Desempenho
-- Média ponderada (padrão de mercado): nota = Σ(nota × peso) ÷ Σ(pesos aplicados).
-- Pesos padrão: comportamentais 7,5 e estratégicas/técnicas 10
--   → não líderes: 8 comportamentais com 12,5% cada;
--   → líderes: comportamentais 60% e estratégicas 40%.
-- Os pesos ficam gravados por trimestre (gpp.des_pesos). Trimestre sem pesos
-- gravados (1T a 3T/26) continua com pesos iguais, como antes.
-- =====================================================================

alter table gpp.des_competencias add column if not exists peso numeric(6,2) not null default 10 check (peso >= 0);
update gpp.des_competencias set peso = case when tipo = 'comportamental' then 7.5 else 10 end;

create table if not exists gpp.des_pesos (
  trimestre text not null,
  competencia_id integer not null references gpp.des_competencias(id),
  peso numeric(6,2) not null check (peso >= 0),
  primary key (trimestre, competencia_id)
);
alter table gpp.des_pesos enable row level security;

-- grava o peso padrão da biblioteca para as competências da matriz que ainda não têm peso
create or replace function gpp.des_garantir_pesos(p_tri text) returns integer
language plpgsql security definer set search_path to '' as $$
declare v_n int;
begin
  insert into gpp.des_pesos (trimestre, competencia_id, peso)
  select distinct i.trimestre, i.competencia_id, k.peso
  from gpp.des_itens i join gpp.des_competencias k on k.id = i.competencia_id
  where i.trimestre = p_tri
  on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ---------------- Views ponderadas ----------------
create or replace view gpp.v_des_comp as
 SELECT a.id AS avaliacao_id, a.trimestre, a.avaliado_id, a.tipo, a.e_lider, i.competencia_id,
    avg(n.nota) AS media, (count(*))::integer AS itens,
    coalesce(max(p.peso), 1) AS peso
   FROM gpp.des_avaliacoes a
     JOIN gpp.des_notas n ON n.avaliacao_id = a.id
     JOIN gpp.des_itens i ON i.id = n.item_id
     LEFT JOIN gpp.des_pesos p ON p.trimestre = a.trimestre AND p.competencia_id = i.competencia_id
  WHERE a.respondida_em IS NOT NULL AND ((NOT i.so_lideres) OR a.e_lider)
  GROUP BY a.id, a.trimestre, a.avaliado_id, a.tipo, a.e_lider, i.competencia_id;

create or replace view gpp.v_des_pessoa as
 SELECT trimestre, avaliado_id, bool_or(e_lider) AS e_lider,
    sum(media * peso) FILTER (WHERE tipo = 'auto') / nullif(sum(peso) FILTER (WHERE tipo = 'auto'), 0) AS nota_auto,
    sum(media * peso) FILTER (WHERE tipo = 'gestor') / nullif(sum(peso) FILTER (WHERE tipo = 'gestor'), 0) AS nota_gestor,
    sum(media * peso) FILTER (WHERE tipo = 'auto') / nullif(sum(peso) FILTER (WHERE tipo = 'auto'), 0) / 3 * 100 AS indice_auto,
    sum(media * peso) FILTER (WHERE tipo = 'gestor') / nullif(sum(peso) FILTER (WHERE tipo = 'gestor'), 0) / 3 * 100 AS indice_gestor,
    sum(media * peso) FILTER (WHERE tipo = 'auto') / nullif(sum(peso) FILTER (WHERE tipo = 'auto'), 0)
      - sum(media * peso) FILTER (WHERE tipo = 'gestor') / nullif(sum(peso) FILTER (WHERE tipo = 'gestor'), 0) AS gap
   FROM gpp.v_des_comp
  WHERE peso > 0
  GROUP BY trimestre, avaliado_id;

create or replace view gpp.v_des_org_comp as
 SELECT trimestre, competencia_id, (count(*))::integer AS n, avg(media) AS media,
    ((avg(media) - 1) / 2) * 100 AS maturidade,
    100.0 * count(*) FILTER (WHERE media >= 3) / count(*) AS pct_3,
    100.0 * count(*) FILTER (WHERE media = 4) / count(*) AS pct_4,
    max(peso) AS peso
   FROM gpp.v_des_comp
  WHERE tipo = 'gestor'
  GROUP BY trimestre, competencia_id;

create or replace view gpp.v_des_org as
 SELECT trimestre,
    sum(maturidade * peso) / nullif(sum(peso), 0) AS maturidade,
    (count(*))::integer AS competencias
   FROM gpp.v_des_org_comp
  WHERE peso > 0
  GROUP BY trimestre;

-- ---------------- RPCs ----------------
create or replace function public.gpp_admin_des_salvar_pesos(p_trimestre text, p_pesos jsonb)
returns integer language plpgsql security definer set search_path to '' as $$
declare v_tri text := upper(trim(p_trimestre)); v_n int;
begin
  perform gpp.exigir_admin();
  if v_tri !~ '^[1-4]T/[0-9]{2}$' then raise exception 'Trimestre inválido. Use o formato 4T/26.'; end if;
  if exists (select 1 from jsonb_each_text(coalesce(p_pesos, '{}')) e
             where e.value !~ '^[0-9]+([.,][0-9]+)?$' or replace(e.value, ',', '.')::numeric > 1000) then
    raise exception 'Os pesos devem ser números entre 0 e 1000.'; end if;
  if (select coalesce(sum(replace(e.value, ',', '.')::numeric), 0) from jsonb_each_text(coalesce(p_pesos, '{}')) e) <= 0 then
    raise exception 'Informe ao menos um peso maior que zero.'; end if;
  insert into gpp.des_pesos (trimestre, competencia_id, peso)
  select v_tri, e.key::int, replace(e.value, ',', '.')::numeric
  from jsonb_each_text(p_pesos) e
  where exists (select 1 from gpp.des_competencias k where k.id = e.key::int)
  on conflict (trimestre, competencia_id) do update set peso = excluded.peso;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.gpp_admin_des_salvar_competencia(p jsonb)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare v_id int := nullif(p ->> 'id', '')::int; v_nome text := trim(coalesce(p ->> 'nome', '')); v_tipo text := coalesce(nullif(p ->> 'tipo', ''), 'comportamental');
        v_comp text[]; v_peso numeric := nullif(replace(p ->> 'peso', ',', '.'), '')::numeric;
begin
  perform gpp.exigir_admin();
  if v_nome = '' then raise exception 'Informe o nome da competência.'; end if;
  if v_tipo not in ('comportamental', 'estrategica', 'tecnica') then raise exception 'Tipo inválido.'; end if;
  if v_peso is not null and (v_peso < 0 or v_peso > 1000) then raise exception 'O peso deve ficar entre 0 e 1000.'; end if;
  v_comp := array(select trim(x) from jsonb_array_elements_text(coalesce(p -> 'comportamentos', '[]')) x where trim(x) <> '');
  begin
    if v_id is null then
      insert into gpp.des_competencias (nome, tipo, valor, descricao, comportamentos, so_lideres, ordem, ativo, peso)
      values (v_nome, v_tipo, nullif(trim(p ->> 'valor'), ''), nullif(trim(p ->> 'descricao'), ''), v_comp,
              coalesce((p ->> 'so_lideres')::boolean, v_tipo = 'estrategica'),
              coalesce(nullif(p ->> 'ordem', '')::int, (select coalesce(max(ordem), 0) + 10 from gpp.des_competencias)),
              coalesce((p ->> 'ativo')::boolean, true),
              coalesce(v_peso, case when v_tipo = 'comportamental' then 7.5 else 10 end))
      returning id into v_id;
    else
      update gpp.des_competencias set nome = v_nome, tipo = v_tipo, valor = nullif(trim(p ->> 'valor'), ''),
        descricao = nullif(trim(p ->> 'descricao'), ''), comportamentos = v_comp,
        so_lideres = coalesce((p ->> 'so_lideres')::boolean, so_lideres),
        ordem = coalesce(nullif(p ->> 'ordem', '')::int, ordem), ativo = coalesce((p ->> 'ativo')::boolean, ativo),
        peso = coalesce(v_peso, peso)
      where id = v_id;
      if not found then raise exception 'Competência não encontrada.'; end if;
    end if;
  exception when unique_violation then raise exception 'Já existe uma competência com o nome "%".', v_nome;
  end;
  return v_id;
end $function$;

create or replace function public.gpp_admin_des_copiar_matriz(p_de text, p_para text)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare v_para text := upper(trim(p_para)); v_n int;
begin
  perform gpp.exigir_admin();
  if v_para !~ '^[1-4]T/[0-9]{2}$' then raise exception 'Trimestre inválido. Use o formato 4T/26.'; end if;
  if exists (select 1 from gpp.des_itens where trimestre = v_para) then raise exception '% já tem matriz.', v_para; end if;
  insert into gpp.des_itens (trimestre, ordem, competencia_id, texto, so_lideres)
  select v_para, ordem, competencia_id, texto, so_lideres from gpp.des_itens where trimestre = p_de;
  get diagnostics v_n = row_count;
  if v_n = 0 then raise exception 'O trimestre % não tem matriz para copiar.', p_de; end if;
  -- copia os pesos do trimestre de origem; o que faltar recebe o peso padrão da biblioteca
  insert into gpp.des_pesos (trimestre, competencia_id, peso)
  select v_para, competencia_id, peso from gpp.des_pesos where trimestre = p_de
  on conflict do nothing;
  perform gpp.des_garantir_pesos(v_para);
  return v_n;
end $function$;

create or replace function gpp.abrir_ciclo_desempenho(p_trimestre text, p_prazo date DEFAULT NULL::date, p_participantes uuid[] DEFAULT NULL::uuid[])
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare v_tri text := upper(trim(p_trimestre)); v_ciclo uuid; v_prazo timestamptz; v_ids uuid[]; v_de text;
begin
  if v_tri !~ '^[1-4]T/[0-9]{2}$' then raise exception 'Trimestre inválido. Use o formato 4T/26.'; end if;
  if exists (select 1 from gpp.ciclos where modulo = 'desempenho' and status = 'aberto') then
    raise exception 'Já existe uma Avaliação de Desempenho aberta. Encerre-a antes.'; end if;
  if exists (select 1 from gpp.ciclos where modulo = 'desempenho' and trimestre = v_tri)
     or exists (select 1 from gpp.des_avaliacoes where trimestre = v_tri) then
    raise exception 'O trimestre % já tem Avaliação de Desempenho.', v_tri; end if;
  if nullif(trim(gpp.cfg('url_app')), '') is null then raise exception 'Endereço do site ainda não configurado (url_app).'; end if;

  if not exists (select 1 from gpp.des_itens where trimestre = v_tri) then
    select trimestre into v_de from gpp.des_itens order by gpp.ordem_trimestre(trimestre) desc limit 1;
    if v_de is null then raise exception 'Monte a matriz de competências de % antes de abrir.', v_tri; end if;
    insert into gpp.des_itens (trimestre, ordem, competencia_id, texto, so_lideres)
    select v_tri, ordem, competencia_id, texto, so_lideres from gpp.des_itens where trimestre = v_de;
    insert into gpp.des_pesos (trimestre, competencia_id, peso)
    select v_tri, competencia_id, peso from gpp.des_pesos where trimestre = v_de
    on conflict do nothing;
  end if;
  perform gpp.des_garantir_pesos(v_tri);   -- pesos ficam gravados na abertura do ciclo

  v_ids := coalesce(p_participantes, array(select id from gpp.organizadores where ativo and gestor_id is not null));
  perform gpp.des_validar(v_ids);
  v_prazo := ((coalesce(p_prazo, gpp.hoje() + coalesce(gpp.cfg('des_dias_resposta'), '10')::int))::timestamp + time '23:59')
             at time zone 'America/Sao_Paulo';
  if v_prazo <= now() then raise exception 'O prazo precisa ser uma data futura.'; end if;
  insert into gpp.ciclos (modulo, trimestre, prazo) values ('desempenho', v_tri, v_prazo) returning id into v_ciclo;
  return gpp.des_incluir(v_ciclo, v_ids);
end $function$;

-- painel: acrescenta os pesos gravados por trimestre
create or replace function public.gpp_admin_des_pesos()
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform gpp.exigir_admin();
  return (select coalesce(jsonb_agg(jsonb_build_object('trimestre', trimestre, 'competencia_id', competencia_id, 'peso', peso)), '[]')
          from gpp.des_pesos);
end $$;

revoke execute on function public.gpp_admin_des_salvar_pesos(text, jsonb), public.gpp_admin_des_pesos() from public, anon;
grant execute on function public.gpp_admin_des_salvar_pesos(text, jsonb), public.gpp_admin_des_pesos() to authenticated;
revoke execute on function gpp.des_garantir_pesos(text) from public, anon, authenticated;
