import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location(
    "trace_java_service_calls", ROOT / "runner" / "trace_java_service_calls.py"
)
tracer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(tracer)


class JavaServiceMapperTraceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.backend = Path(self.temp.name)
        self.service_dir = self.backend / "ruoyi-system/src/main/java/com/example/service"
        self.impl_dir = self.backend / "ruoyi-system/src/main/java/com/example/service/impl"
        self.mapper_dir = self.backend / "ruoyi-system/src/main/java/com/example/mapper"
        self.xml_dir = self.backend / "ruoyi-system/src/main/resources/mapper"
        for path in (self.service_dir, self.impl_dir, self.mapper_dir, self.xml_dir):
            path.mkdir(parents=True, exist_ok=True)
        (self.service_dir / "IItemService.java").write_text(
            """package com.example.service;
public interface IItemService {
    java.util.List<Item> selectItems();
}
""", encoding="utf-8"
        )
        (self.impl_dir / "ItemServiceImpl.java").write_text(
            """package com.example.service.impl;
@Service
public class ItemServiceImpl implements IItemService {
    @Autowired
    private ItemMapper itemMapper;

    @Override
    @Transactional
    public java.util.List<Item> selectItems() {
        return itemMapper.selectItems();
    }
}
""", encoding="utf-8"
        )
        (self.mapper_dir / "ItemMapper.java").write_text(
            """package com.example.mapper;
@Repository
public interface ItemMapper {
    java.util.List<Item> selectItems();
}
""", encoding="utf-8"
        )
        (self.xml_dir / "ItemMapper.xml").write_text(
            """<?xml version="1.0"?>
<mapper namespace="com.example.mapper.ItemMapper">
    <select id="selectItems">SELECT id FROM synthetic_item</select>
</mapper>
""", encoding="utf-8"
        )

    def tearDown(self):
        self.temp.cleanup()

    def inventory(self):
        return {
            "source_repository": "kai-cn/car-monit-backend",
            "source_revision": "a"*40,
            "routes": [{
                "method": "GET", "path": "/items/list",
                "source_match_status": "EXACT_SOURCE_MATCH",
                "java_sources": [{
                    "controller": "ItemController", "method_name": "list",
                    "source_file": "ruoyi-admin/src/main/java/com/example/ItemController.java",
                    "source_line": 10,
                    "injected_dependencies": [{"field_name":"itemService","field_type":"IItemService"}],
                    "direct_dependency_calls": [{"field_name":"itemService","method_name":"selectItems"}]
                }]
            }]
        }

    def test_traces_controller_service_implementation_and_mapper_xml(self):
        result = tracer.build_trace(self.inventory(), self.backend)
        source = result["routes"][0]["java_sources"][0]
        service = source["service_call_traces"][0]
        self.assertEqual(service["status"], "SERVICE_IMPLEMENTATION_FOUND")
        implementation = service["implementations"][0]
        self.assertEqual(implementation["implementation_class"], "ItemServiceImpl")
        self.assertTrue(implementation["transactional_annotation_present"])
        mapper_call = implementation["direct_dependency_calls"][0]
        self.assertEqual(mapper_call["dependency_kind"], "MAPPER")
        self.assertEqual(mapper_call["mapper_evidence"]["status"], "XML_STATEMENT_FOUND")
        self.assertEqual(mapper_call["mapper_evidence"]["xml_sources"][0]["statement_kind"], "select")
        self.assertEqual(result["summary"]["mapper_xml_statement_matches"], 1)

    def test_reports_missing_service_implementation_without_guessing(self):
        (self.impl_dir / "ItemServiceImpl.java").unlink()
        result = tracer.build_trace(self.inventory(), self.backend)
        service = result["routes"][0]["java_sources"][0]["service_call_traces"][0]
        self.assertEqual(service["status"], "SERVICE_IMPLEMENTATION_NOT_FOUND")

    def test_reports_mapper_interface_without_matching_xml_statement(self):
        (self.xml_dir / "ItemMapper.xml").write_text(
            '<mapper namespace="com.example.mapper.ItemMapper"><select id="other">SELECT 1</select></mapper>',
            encoding="utf-8"
        )
        result = tracer.build_trace(self.inventory(), self.backend)
        service = result["routes"][0]["java_sources"][0]["service_call_traces"][0]
        mapper = service["implementations"][0]["direct_dependency_calls"][0]["mapper_evidence"]
        self.assertEqual(mapper["status"], "NO_XML_STATEMENT_FOUND")


if __name__ == "__main__":
    unittest.main()
