-- Update the attendance setting. Previous attendance and point entries stay intact.
update public.groups
set data = jsonb_set(data, '{attPts}', '10'::jsonb),
    version = version + 1,
    updated_at = now()
where data->'attPts' in ('1'::jsonb, '2'::jsonb, '3'::jsonb);
