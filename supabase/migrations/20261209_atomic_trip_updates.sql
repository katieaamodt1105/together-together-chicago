-- Together, Together — additive concurrency-safe trip updates
-- Review this file before running it in Supabase SQL Editor.
-- This migration does NOT modify existing rows, policies, grants, or tables.
-- The public planner intentionally remains a no-login shared space. The selected
-- traveler name is a display label, not authentication; visitors can impersonate
-- another name. Do not store sensitive information in this planner.

create or replace function public.tt_set_person_value(p_bucket text,p_person text,p_value jsonb)
returns jsonb language plpgsql set search_path = public, pg_temp as $$
declare allowed_buckets constant text[] := array['dateVotes','stayVotes','lookVotes','cubsVotes','activityVotes'];
begin
  if p_bucket is null or not (p_bucket = any(allowed_buckets)) then raise exception 'Unsupported vote category.' using errcode='22023'; end if;
  if p_person is null or not (p_person = any(array['Katie','Kristi','Vanessa','Becca','Mel'])) then raise exception 'Choose one of the five trip members.' using errcode='22023'; end if;
  if p_value is null then raise exception 'Invalid vote value.' using errcode='22023'; end if;
  if p_bucket='cubsVotes' and p_value not in ('"stay_cubs"'::jsonb,'"fly_wed"'::jsonb,'"undecided"'::jsonb) then raise exception 'Invalid Cubs vote.' using errcode='22023'; end if;
  if p_bucket='dateVotes' and p_value not in ('"sat-wed"'::jsonb,'"fri-wed"'::jsonb,'"sat-fri"'::jsonb,'"sun-fri"'::jsonb) then raise exception 'Invalid date vote.' using errcode='22023'; end if;
  if p_bucket in ('stayVotes','lookVotes') and jsonb_typeof(p_value)<>'string' then raise exception 'This vote must be a string.' using errcode='22023'; end if;
  if p_bucket='activityVotes' and jsonb_typeof(p_value)<>'array' then raise exception 'Activity votes must be an array.' using errcode='22023'; end if;
  if p_bucket='activityVotes' and jsonb_array_length(p_value)>3 then raise exception 'Choose no more than three activities.' using errcode='22023'; end if;
  if p_bucket='activityVotes' and exists (select 1 from jsonb_array_elements_text(p_value) choice where choice not in ('Second City','Architecture River Boat Tour','Art Institute','Museum of Illusions','Kingston Mines blues','Green Mill jazz','Wicker Park shopping crawl')) then raise exception 'Choose from the published activity shortlist.' using errcode='22023'; end if;
  if p_bucket='activityVotes' and (select count(distinct value) from jsonb_array_elements_text(p_value))<>jsonb_array_length(p_value) then raise exception 'Activity choices must be unique.' using errcode='22023'; end if;
  update public.trip_data set data=jsonb_set(jsonb_set(coalesce(data,'{}'::jsonb),array[p_bucket],coalesce(data->p_bucket,'{}'::jsonb),true),array[p_bucket,p_person],p_value,true),updated_at=now() where id=1;
  if not found then raise exception 'Trip record is not initialized.'; end if;
  return (select data from public.trip_data where id=1);
end; $$;

create or replace function public.tt_set_trip_value(p_key text,p_value jsonb)
returns jsonb language plpgsql set search_path = public, pg_temp as $$
declare allowed_keys constant text[] := array['days','stays','check','notes','lookNotes','activityPreferences','moodboardItems'];
begin
  if p_key is null or not (p_key = any(allowed_keys)) then raise exception 'Unsupported planner field.' using errcode='22023'; end if;
  if p_value is null then raise exception 'Planner value cannot be null.' using errcode='22023'; end if;
  if p_key in ('days','stays','check','activityPreferences','moodboardItems') and jsonb_typeof(p_value)<>'array' then raise exception 'This planner field must be an array.' using errcode='22023'; end if;
  if p_key in ('notes','lookNotes') and jsonb_typeof(p_value)<>'string' then raise exception 'This planner field must be text.' using errcode='22023'; end if;
  update public.trip_data set data=jsonb_set(coalesce(data,'{}'::jsonb),array[p_key],p_value,true),updated_at=now() where id=1;
  if not found then raise exception 'Trip record is not initialized.'; end if;
  return (select data from public.trip_data where id=1);
end; $$;

create or replace function public.tt_update_traveler_flight(p_person text,p_flight jsonb)
returns jsonb language plpgsql set search_path = public, pg_temp as $$
begin
  if p_person is null or not (p_person = any(array['Katie','Kristi','Vanessa','Becca','Mel'])) then raise exception 'Choose one of the five trip members.' using errcode='22023'; end if;
  if p_flight is null or jsonb_typeof(p_flight)<>'object' then raise exception 'Flight details must be an object.' using errcode='22023'; end if;
  update public.trip_data set data=jsonb_set(
    jsonb_set(coalesce(data,'{}'::jsonb),'{flights}',case when jsonb_typeof(data->'flights')='object' then data->'flights' else '{}'::jsonb end,true),
    array['flights',p_person],coalesce(data->'flights'->p_person,'{}'::jsonb)||p_flight,true),updated_at=now() where id=1;
  if not found then raise exception 'Trip record is not initialized.'; end if;
  return (select data from public.trip_data where id=1);
end; $$;

create or replace function public.tt_add_moodboard_item(p_item jsonb)
returns jsonb language plpgsql set search_path = public, pg_temp as $$
declare item_id text; item_url text;
begin
  if p_item is null or jsonb_typeof(p_item)<>'object' then raise exception 'Moodboard item must be an object.' using errcode='22023'; end if;
  item_url:=p_item->>'url';
  if item_url is null or item_url !~* '^https?://' or length(item_url)>2048 then raise exception 'Add a valid http or https image/reference URL.' using errcode='22023'; end if;
  if length(coalesce(p_item->>'caption',''))>240 then raise exception 'Caption is too long.' using errcode='22023'; end if;
  item_id:=coalesce(nullif(p_item->>'id',''),gen_random_uuid()::text);
  update public.trip_data set data=jsonb_set(coalesce(data,'{}'::jsonb),'{moodboardItems}',
    case when jsonb_typeof(data->'moodboardItems')='array' then data->'moodboardItems' else '[]'::jsonb end
    || jsonb_build_array(jsonb_build_object('id',item_id,'url',item_url,'caption',left(coalesce(p_item->>'caption',''),240),'addedBy',left(coalesce(p_item->>'addedBy',''),40),'createdAt',now())),true),
    updated_at=now() where id=1 and jsonb_array_length(case when jsonb_typeof(data->'moodboardItems')='array' then data->'moodboardItems' else '[]'::jsonb end)<100;
  if not found then raise exception 'Trip record missing or moodboard full (100 references).'; end if;
  return (select data->'moodboardItems' from public.trip_data where id=1);
end; $$;

create or replace function public.tt_remove_moodboard_item(p_item_id text)
returns jsonb language plpgsql set search_path = public, pg_temp as $$
begin
  if p_item_id is null or length(p_item_id)>80 then raise exception 'Invalid moodboard item id.' using errcode='22023'; end if;
  update public.trip_data set data=jsonb_set(coalesce(data,'{}'::jsonb),'{moodboardItems}',
    coalesce((select jsonb_agg(item) from jsonb_array_elements(case when jsonb_typeof(data->'moodboardItems')='array' then data->'moodboardItems' else '[]'::jsonb end) item where item->>'id'<>p_item_id),'[]'::jsonb),true),
    updated_at=now() where id=1;
  if not found then raise exception 'Trip record is not initialized.'; end if;
  return (select data->'moodboardItems' from public.trip_data where id=1);
end; $$;

-- SECURITY INVOKER (the default): existing trip_data RLS and grants continue to apply.
revoke all on function public.tt_set_person_value(text,text,jsonb) from public;
revoke all on function public.tt_set_trip_value(text,jsonb) from public;
revoke all on function public.tt_update_traveler_flight(text,jsonb) from public;
revoke all on function public.tt_add_moodboard_item(jsonb) from public;
revoke all on function public.tt_remove_moodboard_item(text) from public;
grant execute on function public.tt_set_person_value(text,text,jsonb) to anon,authenticated;
grant execute on function public.tt_set_trip_value(text,jsonb) to anon,authenticated;
grant execute on function public.tt_update_traveler_flight(text,jsonb) to anon,authenticated;
grant execute on function public.tt_add_moodboard_item(jsonb) to anon,authenticated;
grant execute on function public.tt_remove_moodboard_item(text) to anon,authenticated;

-- Existing data, policies, grants, tables, and claim_trip_look remain untouched.
