-- Tyck till under testet. Alla kan skicka, ingen kan läsa via appen.
-- Svaren läser du i Supabase: Table Editor → feedback, och bilderna under Storage → feedback.
create table public.feedback (
  id uuid primary key default gen_random_uuid(),
  user_id uuid default auth.uid() references auth.users on delete set null,
  kind text not null default '' check (kind in ('', 'fel', 'krangligt', 'ide', 'gillar')),
  text text not null default '' check (length(text) <= 4000),
  context jsonb not null default '{}' check (jsonb_typeof(context) = 'object' and pg_column_size(context) < 4000),
  image text check (length(image) <= 200),
  created_at timestamptz not null default now(),
  check (length(text) > 0 or kind <> '' or image is not null)
);
create index on public.feedback (user_id);
alter table public.feedback enable row level security;
create policy "alla kan tycka till" on public.feedback for insert to anon, authenticated
  with check (user_id is not distinct from (select auth.uid())
    and (image is null or ((select auth.uid()) is not null and image = (select auth.uid())::text || '/' || id::text || '.jpg')));
revoke all on public.feedback from anon, authenticated;
grant insert (id, kind, text, context, image) on public.feedback to anon, authenticated;

-- Skärmbilder: privat, bara jpeg, högst 2 MB, var och en i sin egen mapp
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('feedback', 'feedback', false, 2097152, array['image/jpeg']);
create policy "ladda upp egen skärmbild" on storage.objects for insert to authenticated
  with check (bucket_id = 'feedback' and (storage.foldername(name))[1] = (select auth.uid())::text);
