-- API 启动依赖但迁移脚本未覆盖的两处补建（幂等）
-- 1) jl_data01.dim_plate_color：PlateColorDictionary 启动时读取（数据来自 carmonit.sys_dict_data 的 plate_color 字典）
CREATE TABLE IF NOT EXISTS jl_data01.dim_plate_color (
  dict_type varchar(64) NOT NULL,
  code      integer     NOT NULL,
  name      varchar(64) NOT NULL,
  sort      integer     DEFAULT 0,
  PRIMARY KEY (dict_type, code)
);

INSERT INTO jl_data01.dim_plate_color (dict_type, code, name, sort) VALUES
  ('plate_color', 0,  '蓝色', 1),
  ('plate_color', 1,  '黄色', 2),
  ('plate_color', 3,  '黑色', 3),
  ('plate_color', 6,  '白色', 4),
  ('plate_color', 5,  '绿色', 5),
  ('plate_color', 9,  '其他', 99),
  ('plate_color', 93, '黄绿双拼底黑字', 93),
  ('plate_color', 4,  '渐变绿底黑字', 94)
ON CONFLICT (dict_type, code) DO NOTHING;
