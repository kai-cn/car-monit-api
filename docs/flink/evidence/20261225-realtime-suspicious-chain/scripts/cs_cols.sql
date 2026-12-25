\pset pager off
select column_name from information_schema.columns where table_schema='carmonit' and table_name='car_suspicious' order by ordinal_position;
