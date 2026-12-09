-- «Мой город»: новые здания (рынок, баня, мастерская, библиотека, медресе). Только каталог, колонок и функций не меняет.
create or replace function public._oasis_city_catalog()
returns table (code text, cost integer, lessons integer)
language sql immutable set search_path = pg_catalog as $$
  values ('well',6,0), ('house',5,0), ('garden',7,0), ('bakery',8,0),
         ('park',8,0), ('flowers',4,0), ('palms',6,0), ('fountain',10,0),
         ('market',9,1), ('bathhouse',12,2), ('workshop',14,2),
         ('mosque',15,1), ('school',16,2), ('tower',18,3),
         ('clinic',19,4), ('library',17,4), ('madrasa',20,5), ('university',24,6)
$$;
notify pgrst, 'reload schema';
