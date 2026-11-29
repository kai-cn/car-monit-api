import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location(
    "import_java_route_sources", ROOT / "runner" / "import_java_route_sources.py"
)
routes = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(routes)


class JavaRouteSourceImporterTests(unittest.TestCase):
    def test_maps_class_and_method_annotations_and_parameter_name_differences(self):
        with tempfile.TemporaryDirectory() as tmp:
            backend = Path(tmp)
            controller = backend / "ruoyi-admin/src/main/java/com/ruoyi/web/controller/com/example/ItemController.java"
            controller.parent.mkdir(parents=True)
            controller.write_text(
                """package com.example;
@RestController
@RequestMapping("/base/items")
public class ItemController {
    @Autowired
    private ItemService itemService;

    // @GetMapping("/not-a-route")
    @PreAuthorize("@ss.hasPermi('items:list')")
    @GetMapping(value = "/list", produces = "application/json")
    public TableDataInfo list(ItemQuery query) { return itemService.selectItems(query); }

    @RequestMapping(value = "/{id}", method = RequestMethod.GET)
    public AjaxResult get(@PathVariable("id") String id) { return null; }

    @PostMapping
    public AjaxResult create(@RequestBody Item item) { return null; }
}
""",
                encoding="utf-8"
            )
            contract = {"endpoints":[
                {"method":"GET","path":"/base/items/list","kind":"table"},
                {"method":"GET","path":"/base/items/{itemId}","kind":"raw_entity"},
                {"method":"POST","path":"/base/items","kind":"ajax"}
            ]}
            result = routes.build_inventory(contract, backend, "a"*40)
            self.assertEqual(result["summary"]["exact_source_matches"], 2)
            self.assertEqual(result["summary"]["template_shape_matches"], 1)
            list_route = result["routes"][0]["java_sources"][0]
            self.assertTrue(list_route["preauthorize_annotation_present"])
            self.assertEqual(list_route["method_name"], "list")
            self.assertEqual(list_route["source_line"], 11)
            self.assertEqual(list_route["injected_dependencies"][0]["field_name"], "itemService")
            self.assertEqual(list_route["direct_dependency_calls"][0]["method_name"], "selectItems")
            self.assertEqual(result["routes"][1]["source_match_status"],
                             "TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER")

    def test_reports_missing_and_ambiguous_java_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            backend = Path(tmp)
            root = backend / "ruoyi-admin/src/main/java/com/ruoyi/web/controller/com/example"
            root.mkdir(parents=True)
            for name in ("FirstController", "SecondController"):
                (root / f"{name}.java").write_text(
                    f"""package com.example;
@RestController
@RequestMapping("/api/items")
public class {name} {{
    @GetMapping("/list")
    public Object list() {{ return null; }}
}}
""", encoding="utf-8"
                )
            contract = {"endpoints":[
                {"method":"GET","path":"/api/items/list"},
                {"method":"DELETE","path":"/api/items/{id}"}
            ]}
            result = routes.build_inventory(contract, backend, "b"*40)
            self.assertEqual(result["summary"]["ambiguous_matches"], 1)
            self.assertEqual(result["summary"]["java_source_not_found"], 1)

    def test_request_mapping_without_method_is_not_guessed_as_get(self):
        with tempfile.TemporaryDirectory() as tmp:
            backend = Path(tmp)
            root = backend / "ruoyi-admin/src/main/java/com/ruoyi/web/controller/com/example"
            root.mkdir(parents=True)
            (root / "AnyController.java").write_text(
                """package com.example;
@RequestMapping("/api/items")
public class AnyController {
    @RequestMapping("/list")
    public Object list() { return null; }
}
""", encoding="utf-8"
            )
            result = routes.build_inventory(
                {"endpoints":[{"method":"GET","path":"/api/items/list"}]},
                backend, "c"*40
            )
            self.assertEqual(result["summary"]["java_source_not_found"], 1)
            self.assertEqual(result["java_routes"][0]["method"], "ANY")


if __name__ == "__main__":
    unittest.main()
