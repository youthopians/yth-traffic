-- YTH Project Management · chat, and stricter separation of admin and team access
-- Run once in the Supabase SQL editor, after schema.sql. Safe to run again.

-- ---------- who is who ----------
create or replace function public.yth_team_id() returns text
language sql stable security definer set search_path = public as $$
  select id from public.docs where collection='team' and data->>'userId'=(auth.uid())::text limit 1;
$$;

-- Is this person (team id) on this task?
create or replace function public.yth_on_task(t jsonb, pid text) returns boolean
language sql immutable as $$
  select pid is not null and coalesce(
    t->>'assigneeId'=pid or t->>'reviewerId'=pid
    or coalesce(t->'assigneeIds','[]'::jsonb) ? pid or coalesce(t->'contributors','[]'::jsonb) ? pid, false);
$$;

-- Is the signed-in person a lead, on a task, or on the crew of this project?
create or replace function public.yth_on_project(pr text) returns boolean
language sql stable security definer set search_path = public as $$
  with me as (select public.yth_team_id() as id)
  select exists (
    select 1 from public.docs d, me where me.id is not null and (
      (d.collection='projects' and d.id=pr and (coalesce(d.data->'leadIds','[]'::jsonb) ? me.id or d.data->>'leadId'=me.id))
      or (d.collection='tasks' and d.data->>'projectId'=pr and public.yth_on_task(d.data,me.id))
      or (d.collection='shoots' and d.data->>'projectId'=pr and coalesce(d.data->'crewIds','[]'::jsonb) ? me.id)));
$$;

-- ---------- team members read only their own work; admins read everything ----------
-- A member sees only tasks they are assigned to or reviewing, not other people's tasks on the same project
drop policy if exists docs_read on public.docs;
create policy docs_read on public.docs for select to authenticated
using (
  (select public.yth_is_admin())
  or (collection='config' and id='app')
  or ((select public.yth_is_member()) and case collection
        when 'team' then true
        when 'shoots' then true
        when 'tasks' then public.yth_on_task(data,(select public.yth_team_id()))
        when 'projects' then public.yth_on_project(id)
        when 'retainers' then coalesce(data->'responsibleIds','[]'::jsonb) ? (select public.yth_team_id())
        when 'inbox' then id=(select public.yth_team_id())
        else false end)
);

-- Members change only tasks they are on, and their own notification box
drop policy if exists docs_member_insert on public.docs;
create policy docs_member_insert on public.docs for insert to authenticated
with check ((select public.yth_is_member()) and (
  (collection='tasks' and public.yth_on_task(data,(select public.yth_team_id())))
  or (collection='inbox' and id=(select public.yth_team_id()))));
drop policy if exists docs_member_update on public.docs;
create policy docs_member_update on public.docs for update to authenticated
using ((select public.yth_is_member()) and (
  (collection='tasks' and public.yth_on_task(data,(select public.yth_team_id())))
  or (collection='inbox' and id=(select public.yth_team_id()))))
with check ((select public.yth_is_member()) and (
  (collection='tasks' and public.yth_on_task(data,(select public.yth_team_id())))
  or (collection='inbox' and id=(select public.yth_team_id()))));

-- Notifying someone goes through this, so nobody needs to read another person's box
create or replace function public.yth_notify(target text, body text, task_id text default null) returns void
language plpgsql security definer set search_path = public as $$
declare item jsonb;
begin
  if not (public.yth_is_admin() or public.yth_is_member()) then raise exception 'permission denied'; end if;
  if target <> '_admins' and not exists (select 1 from public.docs where collection='team' and id=target) then return; end if;
  item := jsonb_build_object('id',gen_random_uuid()::text,'at',to_char(now() at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
    'text',left(body,300),'taskId',task_id,'read',false);
  insert into public.docs(collection,id,data) values ('inbox',target,jsonb_build_object('items',jsonb_build_array(item)))
  on conflict (collection,id) do update set updated_at=now(), data=jsonb_build_object('items',
    (select jsonb_agg(x order by n) from (
      select x,n from jsonb_array_elements(jsonb_build_array(item) || coalesce(public.docs.data->'items','[]'::jsonb)) with ordinality e(x,n) order by n limit 60) s));
end; $$;

-- ---------- chat ----------
-- Rooms: team · admins · project:<project id> · dm:<login id>:<login id> (smaller id first)
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  room text not null,
  sender uuid not null default auth.uid(),
  body text not null default '' check (char_length(body) <= 4000),
  files jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists messages_room_time on public.messages(room, created_at desc);
create index if not exists messages_time on public.messages(created_at desc);
create table if not exists public.chat_reads (
  user_id uuid not null default auth.uid(),
  room text not null,
  last_read_at timestamptz not null,
  primary key (user_id, room)
);
alter table public.messages enable row level security;
alter table public.chat_reads enable row level security;

create or replace function public.yth_can_room(r text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when r='team' then public.yth_is_admin() or public.yth_is_member()
    when r='admins' then public.yth_is_admin()
    when r like 'project:%' then public.yth_is_admin() or public.yth_on_project(substr(r,9))
    -- private messages: only the two people, admins included in "nobody else"
    when r like 'dm:%:%' then (public.yth_is_admin() or public.yth_is_member())
      and split_part(r,':',2) < split_part(r,':',3) and split_part(r,':',4)=''
      and (auth.uid())::text in (split_part(r,':',2), split_part(r,':',3))
    else false end;
$$;

-- The server sets who sent a message and when
create or replace function public.yth_stamp_message() returns trigger language plpgsql as $$
begin new.sender := auth.uid(); new.created_at := now(); return new; end; $$;
drop trigger if exists yth_stamp_message on public.messages;
create trigger yth_stamp_message before insert on public.messages for each row execute function public.yth_stamp_message();

drop policy if exists msg_read on public.messages;
create policy msg_read on public.messages for select to authenticated using (public.yth_can_room(room));
drop policy if exists msg_send on public.messages;
create policy msg_send on public.messages for insert to authenticated with check (sender=auth.uid() and public.yth_can_room(room));
drop policy if exists msg_delete_own on public.messages;
create policy msg_delete_own on public.messages for delete to authenticated using (sender=auth.uid());
drop policy if exists reads_own on public.chat_reads;
create policy reads_own on public.chat_reads for all to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());

revoke all on public.messages, public.chat_reads from anon;
grant select, insert, delete on public.messages to authenticated;
grant select, insert, update on public.chat_reads to authenticated;
revoke execute on function public.yth_notify(text,text,text) from public;
grant execute on function public.yth_team_id(), public.yth_on_project(text), public.yth_on_task(jsonb,text), public.yth_can_room(text), public.yth_notify(text,text,text) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.messages;
exception when duplicate_object then null; end $$;

-- Files sent in chat: a private bucket, opened only by people in that room
insert into storage.buckets (id, name, public) values ('chat','chat', false) on conflict (id) do nothing;
drop policy if exists yth_chat_upload on storage.objects;
create policy yth_chat_upload on storage.objects for insert to authenticated
with check (bucket_id='chat' and public.yth_can_room((storage.foldername(name))[1]));
drop policy if exists yth_chat_read on storage.objects;
create policy yth_chat_read on storage.objects for select to authenticated
using (bucket_id='chat' and public.yth_can_room((storage.foldername(name))[1]));
drop policy if exists yth_chat_delete on storage.objects;
create policy yth_chat_delete on storage.objects for delete to authenticated
using (bucket_id='chat' and owner=auth.uid());
