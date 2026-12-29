create table public.pt_admin_layouts (
  staff_id uuid primary key references public.staff(id) on delete cascade,
  layout jsonb not null default '[]'::jsonb check (jsonb_typeof(layout) = 'array' and jsonb_array_length(layout) <= 32),
  updated_at timestamptz not null default now()
);
alter table public.pt_admin_layouts enable row level security;
revoke all on public.pt_admin_layouts from public, anon, authenticated;
grant select, insert, update on public.pt_admin_layouts to authenticated;
create policy pt_admin_layout_own_read on public.pt_admin_layouts for select to authenticated using ((select auth.uid()) = staff_id and (select public.is_admin()));
create policy pt_admin_layout_own_insert on public.pt_admin_layouts for insert to authenticated with check ((select auth.uid()) = staff_id and (select public.is_admin()));
create policy pt_admin_layout_own_update on public.pt_admin_layouts for update to authenticated using ((select auth.uid()) = staff_id and (select public.is_admin())) with check ((select auth.uid()) = staff_id and (select public.is_admin()));