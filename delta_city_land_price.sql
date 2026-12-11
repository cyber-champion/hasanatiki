-- Расширение острова дороже: было 100/300/800 фиников, стало 300/900/2400 (в 3 раза). Жителей для расширения не меняли: 12/40/90.
create or replace function public._city_land_cost(l int) returns int language sql immutable as $$
  select (array[300,900,2400])[least(2,greatest(0,coalesce(l,0)))+1] $$;
