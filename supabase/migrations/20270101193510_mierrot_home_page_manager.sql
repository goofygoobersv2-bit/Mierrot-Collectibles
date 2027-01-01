-- Mierrot Collectibles: Home Page Manager
-- Drafts are private to Admin; only published configuration is public.
-- Banner images are stored in a dedicated public bucket; only Admins can upload/manage them.

create table if not exists public.home_page_drafts (
  id smallint primary key default 1 check (id = 1),
  config jsonb not null default '{}'::jsonb check (jsonb_typeof(config) = 'object'),
  updated_at timestamptz not null default now()
);

create table if not exists public.home_page_published (
  id smallint primary key default 1 check (id = 1),
  config jsonb not null default '{}'::jsonb check (jsonb_typeof(config) = 'object'),
  published_at timestamptz not null default now()
);

alter table public.home_page_drafts enable row level security;
alter table public.home_page_published enable row level security;

grant select, insert, update on public.home_page_drafts to authenticated;
grant select on public.home_page_published to anon, authenticated;
grant insert, update on public.home_page_published to authenticated;

create policy "home drafts admins read"
on public.home_page_drafts for select
to authenticated
using (public.is_admin());

create policy "home drafts admins insert"
on public.home_page_drafts for insert
to authenticated
with check (public.is_admin());

create policy "home drafts admins update"
on public.home_page_drafts for update
to authenticated
using (public.is_admin())
with check (public.is_admin());

create policy "published home page is public"
on public.home_page_published for select
to anon, authenticated
using (true);

create policy "admins publish home page"
on public.home_page_published for insert
to authenticated
with check (public.is_admin());

create policy "admins update published home page"
on public.home_page_published for update
to authenticated
using (public.is_admin())
with check (public.is_admin());

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('home-banners', 'home-banners', true, 5242880, array['image/jpeg'])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

create policy "home banners are public to read"
on storage.objects for select
to public
using (bucket_id = 'home-banners');

create policy "admins manage home banners"
on storage.objects for all
to authenticated
using (bucket_id = 'home-banners' and public.is_admin())
with check (bucket_id = 'home-banners' and public.is_admin());

with default_config as (
  select jsonb_build_object(
    'announcement', jsonb_build_object('enabled', false, 'text', 'New figures added regularly · Explore Mierrot Collectibles'),
    'banners', '[]'::jsonb,
    'featured_product_ids', '[]'::jsonb,
    'sections', jsonb_build_array(
      jsonb_build_object('id','browse_series','title','Browse by Anime','enabled',true),
      jsonb_build_object('id','new_arrivals','title','New Arrivals','enabled',true),
      jsonb_build_object('id','preorders','title','Pre-Order Spotlight','enabled',true),
      jsonb_build_object('id','featured','title','Featured Figures','enabled',true),
      jsonb_build_object('id','instock','title','In-Stock Now','enabled',true),
      jsonb_build_object('id','browse_brands','title','Browse by Manufacturer','enabled',true),
      jsonb_build_object('id','browse_types','title','Browse by Figure Type','enabled',true),
      jsonb_build_object('id','limited_stock','title','Limited Stock','enabled',true),
      jsonb_build_object('id','recently_viewed','title','Recently Viewed','enabled',true)
    )
  ) as config
)
insert into public.home_page_drafts (id, config)
select 1, config from default_config
on conflict (id) do nothing;

with default_config as (
  select jsonb_build_object(
    'announcement', jsonb_build_object('enabled', false, 'text', 'New figures added regularly · Explore Mierrot Collectibles'),
    'banners', '[]'::jsonb,
    'featured_product_ids', '[]'::jsonb,
    'sections', jsonb_build_array(
      jsonb_build_object('id','browse_series','title','Browse by Anime','enabled',true),
      jsonb_build_object('id','new_arrivals','title','New Arrivals','enabled',true),
      jsonb_build_object('id','preorders','title','Pre-Order Spotlight','enabled',true),
      jsonb_build_object('id','featured','title','Featured Figures','enabled',true),
      jsonb_build_object('id','instock','title','In-Stock Now','enabled',true),
      jsonb_build_object('id','browse_brands','title','Browse by Manufacturer','enabled',true),
      jsonb_build_object('id','browse_types','title','Browse by Figure Type','enabled',true),
      jsonb_build_object('id','limited_stock','title','Limited Stock','enabled',true),
      jsonb_build_object('id','recently_viewed','title','Recently Viewed','enabled',true)
    )
  ) as config
)
insert into public.home_page_published (id, config)
select 1, config from default_config
on conflict (id) do nothing;
