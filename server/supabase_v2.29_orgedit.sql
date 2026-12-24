-- =====================================================================
--  Attendance Management Software · v2.29 권한 제한 해제
--  · 관리 범위가 있는 사용자(로그인 + 사용 승인)는
--      ① 다른 지사를 포함한 모든 회사·조직 추가·수정·삭제
--      ② 근무조 코드·공휴일 등 공통 설정 변경
--      ③ 「보기만」 권한이어도 근태 수정
--    을 모두 저장할 수 있습니다.
--  · 사업장 근태는 여전히 「관리 범위 안의 사업장」만 저장됩니다(범위 밖 사업장은 화면에도 오지 않음).
--  · 되돌리려면 supabase_v2.17_orgperm.sql 을 다시 실행하세요.
--  ※ Supabase 「SQL Editor」에서 이 파일 전체를 붙여넣고 한 번 실행하세요. 여러 번 실행해도 안전합니다.
--    Designed & Developed by Rat Rae Choi
-- =====================================================================

-- 1) 저장 (앱 v2.16 이후)
create or replace function public.shared_put(p_k text, p_v jsonb, p_expect timestamptz, p_device text) returns json
language plpgsql security definer set search_path = public as $$
declare sc jsonb; ts timestamptz := clock_timestamp(); cur public.shared_data; sid text;
begin
  if not public.can_use() then raise exception '사용 권한이 없습니다'; end if;
  sc := public.my_scope();
  if coalesce(sc->>'level','') = '' then raise exception '공유 근태 관리 범위가 없습니다'; end if;
  if length(coalesce(p_v::text,'')) > 20000000 then raise exception '데이터가 너무 큽니다'; end if;

  select * into cur from public.shared_data where k = p_k for update;

  if p_k = 'base' then
    null;                                                     -- 공통 설정: 관리 범위가 있으면 누구나
  elsif p_k like 'site:%' then
    sid := substr(p_k, 6);
    if cur.k is not null and public._site_perm(sc, sid, cur.v->'site'->>'org') is null then raise exception '관리 범위 밖의 사업장입니다'; end if;
    if p_v is not null and public._site_perm(sc, sid, p_v->'site'->>'org') is null then raise exception '관리 범위 밖의 사업장입니다'; end if;
  else
    raise exception '허용되지 않은 항목';
  end if;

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

-- 2) 저장 (예전 앱 v2.15 방식)
create or replace function public.shared_push(p_k text, p_v jsonb, p_device text) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare sc jsonb; ts timestamptz := clock_timestamp(); old jsonb; sid text;
begin
  if not public.can_use() then raise exception '사용 권한이 없습니다'; end if;
  sc := public.my_scope();
  if coalesce(sc->>'level','') = '' then raise exception '공유 근태 관리 범위가 없습니다'; end if;
  if length(coalesce(p_v::text,'')) > 20000000 then raise exception '데이터가 너무 큽니다'; end if;
  if p_k = 'base' then
    null;
  elsif p_k like 'site:%' then
    sid := substr(p_k, 6);
    select v into old from public.shared_data where k = p_k;
    if old is not null and public._site_perm(sc, sid, old->'site'->>'org') is null then raise exception '관리 범위 밖의 사업장입니다'; end if;
    if p_v is not null and public._site_perm(sc, sid, p_v->'site'->>'org') is null then raise exception '관리 범위 밖의 사업장입니다'; end if;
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

grant execute on function public.shared_put(text, jsonb, timestamptz, text) to authenticated;
grant execute on function public.shared_push(text, jsonb, text) to authenticated;
