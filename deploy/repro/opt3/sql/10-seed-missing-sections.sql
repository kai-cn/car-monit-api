-- 补齐被门架/收费站引用但缺失的 3 个 ODS 路段（造数器字典校验需要真实 ODS 键；可重复执行）
INSERT INTO jl_data01.ods_szdn_section (road_code, road_name, section_code, section_name, start_pile_no, end_pile_no, org_code, org_name, org_level_code, org_category, mileage, open_date)
SELECT 'S81','铜宜高速','200R50081360780014','宜遂',207.169,402.816,'020000253','吉安西管理中心','0000001100530012','03',195.647,NULL
WHERE NOT EXISTS (SELECT 1 FROM jl_data01.ods_szdn_section WHERE section_code='200R50081360780014');
INSERT INTO jl_data01.ods_szdn_section (road_code, road_name, section_code, section_name, start_pile_no, end_pile_no, org_code, org_name, org_level_code, org_category, mileage, open_date)
SELECT 'S81','铜宜高速','200R50081360780024','宜遂',238.161,514.664,'030000007','赣州管理中心','0000001100530004','03',276.503,NULL
WHERE NOT EXISTS (SELECT 1 FROM jl_data01.ods_szdn_section WHERE section_code='200R50081360780024');
INSERT INTO jl_data01.ods_szdn_section (road_code, road_name, section_code, section_name, start_pile_no, end_pile_no, org_code, org_name, org_level_code, org_category, mileage, open_date)
SELECT 'G70','福银高速','200R500700000000766000','三清山',698.618,698.618,'030000009','景德镇管理中心','0000001100530005','03',0,NULL
WHERE NOT EXISTS (SELECT 1 FROM jl_data01.ods_szdn_section WHERE section_code='200R500700000000766000');
