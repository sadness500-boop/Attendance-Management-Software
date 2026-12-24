-- =====================================================================
--  Attendance Management Software · v2.29 지사·조직 관리자의 하위 조직 추가·수정·삭제 허용
--  · 지금까지 공통 설정(base: 조직·근무조 코드·공휴일 …)은 「전체」 권한만 저장할 수 있어서
--    지사장 등 조직 단위 관리자가 「회사·조직」에서 하위 조직을 만들거나 지우면 동기화 때 되돌아갔습니다.
--  · 이제 base 의 다른 항목은 그대로 두고 「자기가 수정 권한을 가진 조직 아래의 하위 조직」과
--    사업장 표시 순서(siteOrder)만 바뀐 경우에는 조직 단위 관리자도 저장할 수 있습니다.
--  · 근무조 코드·공휴일·다른 지사 조직 변경은 여전히 「전체」 권한만 가능합니다.
--  ※ supabase_setup.sql → v2.15_scope → v2.16_live → v2.17_orgperm 을 실행한 서버에
--    Supabase 「SQL Editor」에서 이 파일 전체를 붙여넣고 한 번 실행하세요. 여러 번 실행해도 안전합니다.
--    Designed & Developed by Rat Rae Choi
-- =====================================================================

-- 1) base 변경이 「내가 고칠 수 있는 조직 아래 하위 조직 + 사업장 순서」뿐인지
create or replace function public._base_org_edit_ok(p_scope jsonb, p_old jsonb, p_new jsonb) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare o jsonb; ids text[]; id text; a jsonb; b jsonb;
begin
  if p_new is null or p_old is null then return false; end if;
  if not public._scope_can_edit(p_scope) then return false; end if;
  if coalesce(p_scope->>'level','') not in ('org','multi') then return false; end if;
  if (p_old - 'orgs' - 'siteOrder') is distinct from (p_new - 'orgs' - 'siteOrder') then return false; end if;
  select array_agg(distinct x->>'id') into ids
    from (select jsonb_array_elements(coalesce(p_old->'orgs','[]'::jsonb)) x
          union all select jsonb_array_elements(coalesce(p_new->'orgs','[]'::jsonb))) t;
  foreach id in array coalesce(ids, '{}') loop
    select x into a from jsonb_array_elements(coalesce(p_old->'orgs','[]'::jsonb)) x where x->>'id' = id limit 1;
    select x into b from jsonb_array_elements(coalesce(p_new->'orgs','[]'::jsonb)) x where x->>'id' = id limit 1;
    if a is distinct from b then
      foreach o in array array_remove(array[a, b], null) loop
        if coalesce(o->>'parent','') = '' then return false; end if;                       -- 최상위 회사는 전체 권한만
        if coalesce(public._site_perm(p_scope, '', o->>'parent'),'') <> 'edit' then return false; end if;
      end loop;
    end if;
  end loop;
  return true;
end $$;

-- 2) 저장: 사업장마다 「수정」 권한일 때만 + 공통 설정은 위 규칙
create or replace function public.shared_put(p_k text, p_v jsonb, p_expect timestamptz, p_device text) returns json
language plpgsql security definer set search_path = public as $$
declare sc jsonb; ts timestamptz := clock_timestamp(); cur public.shared_data; sid text;
begin
  if not public.can_use() then raise exception '사용 권한이 없습니다'; end if;
  sc := public.my_scope();
  if coalesce(sc->>'level','') = '' then raise exception '공유 근태 관리 범위가 없습니다'; end if;
  if not public._scope_can_edit(sc) then raise exception '보기 전용 권한입니다 — 근태를 고칠 수 없습니다'; end if;
  if length(coalesce(p_v::text,'')) > 20000000 then raise exception '데이터가 너무 큽니다'; end if;

  select * into cur from public.shared_data where k = p_k for update;

  if p_k = 'base' then
    if (sc->>'level' <> 'all' or coalesce(sc->>'perm','edit') = 'view')
       and not public._base_org_edit_ok(sc, (select v from public.shared_data where k = 'base'), p_v) then
      raise exception '조직·근무조 코드 등 공통 설정은 전체 권한만 저장할 수 있습니다 (지사·조직 관리자는 자기 조직 아래 하위 조직만 고칠 수 있음)'; end if;
  elsif p_k like 'site:%' then
    sid := substr(p_k, 6);
    if cur.k is not null and coalesce(public._site_perm(sc, sid, cur.v->'site'->>'org'),'') <> 'edit' then raise exception '이 사업장은 보기만 할 수 있거나 관리 범위 밖입니다'; end if;
    if p_v is not null and coalesce(public._site_perm(sc, sid, p_v->'site'->>'org'),'') <> 'edit' then raise exception '이 사업장은 보기만 할 수 있거나 관리 범위 밖입니다'; end if;
  else
    raise exception '허용되지 않은 항목';
  end if;

  -- 버전 확인 (다른 사람이 먼저 고쳤으면 충돌로 돌려줌 → 앱이 합쳐서 다시 저장)
  if (cur.k is null and p_expect is not null) or (cur.k is not null and cur.updated_at is distinct from p_expect) then
    return json_build_object('ok', false, 'conflict', true, 'k', p_k,
                             'v', cur.v, 'updated_at', cur.updated_at,
                             'by', coalesce((select coalesce(nullif(name,''), email) from public.profiles where id = cur.updated_by), ''));
  end if;

  if p_v is null then
    delete from public.shared_data where k = p_k;
  elsif cur.k is null then
    insert into public.shared_data (k, v, updated_at, updated_by) values (p_k, p_v, ts, auth.uid());
  else
    update public.shared_data set v = p_v, updated_at = ts, updated_by = auth.uid() where k = p_k;
  end if;
  return json_build_object('ok', true, 'k', p_k, 'updated_at', case when p_v is null then null else ts end);
end $$;


create or replace function public.shared_push(p_k text, p_v jsonb, p_device text) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare sc jsonb; ts timestamptz := clock_timestamp(); old jsonb; sid text;
begin
  if not public.can_use() then raise exception '사용 권한이 없습니다'; end if;
  sc := public.my_scope();
  if coalesce(sc->>'level','') = '' then raise exception '공유 근태 관리 범위가 없습니다'; end if;
  if not public._scope_can_edit(sc) then raise exception '보기 전용 권한입니다 — 근태를 고칠 수 없습니다'; end if;
  if length(coalesce(p_v::text,'')) > 20000000 then raise exception '데이터가 너무 큽니다'; end if;
  if p_k = 'base' then
    if (sc->>'level' <> 'all' or coalesce(sc->>'perm','edit') = 'view')
       and not public._base_org_edit_ok(sc, (select v from public.shared_data where k = 'base'), p_v) then
      raise exception '조직·근무조 코드 등 공통 설정은 전체 권한만 저장할 수 있습니다 (지사·조직 관리자는 자기 조직 아래 하위 조직만 고칠 수 있음)'; end if;
  elsif p_k like 'site:%' then
    sid := substr(p_k, 6);
    select v into old from public.shared_data where k = p_k;
    if old is not null and coalesce(public._site_perm(sc, sid, old->'site'->>'org'),'') <> 'edit' then raise exception '이 사업장은 보기만 할 수 있거나 관리 범위 밖입니다'; end if;
    if p_v is not null and coalesce(public._site_perm(sc, sid, p_v->'site'->>'org'),'') <> 'edit' then raise exception '이 사업장은 보기만 할 수 있거나 관리 범위 밖입니다'; end if;
  else
    raise exception '허용되지 않은 항목';
  end if;
  if p_v is null then
    delete from public.shared_data where k = p_k;
  else
    insert into public.shared_data (k, v, updated_at, updated_by) values (p_k, p_v, ts, auth.uid())
    on conflict (k) do update set v = excluded.v, updated_at = ts, updated_by = auth.uid();
  end if;
  return ts;
end $$;



revoke execute on function public._base_org_edit_ok(jsonb, jsonb, jsonb) from public, anon;
grant execute on function public.shared_put(text, jsonb, timestamptz, text) to authenticated;
grant execute on function public.shared_push(text, jsonb, text) to authenticated;
