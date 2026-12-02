#!/usr/bin/env python3
"""Verify simulator JDBC whitelists against the repository's physical GaussDB DDL."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
DDL_PATH = ROOT / "5.表结构说明"
SINK_PATH = ROOT / "car-monit-flink/src/main/java/com/ruoyi/vehicle/flink/SimulatorSourceTableSink.java"
PARSER_PATH = ROOT / "car-monit-flink/src/main/java/com/ruoyi/vehicle/flink/TrafficEventParser.java"
PRODUCER_PATH = ROOT / "car-monit-flink/src/main/java/com/ruoyi/vehicle/flink/TrafficSimulatorProducer.java"

def fail(message):
    print("ERROR:", message, file=sys.stderr)
    raise SystemExit(1)

ddl = DDL_PATH.read_text(encoding="utf-8")
sink = SINK_PATH.read_text(encoding="utf-8")
parser = PARSER_PATH.read_text(encoding="utf-8")
producer = PRODUCER_PATH.read_text(encoding="utf-8")

pattern = re.compile(
    r'register\("([^"]+)",\s*"([^"]+)",\s*\n\s*"([^"]+)",\s*\n\s*"([^"]+)"\);'
)
registrations = list(pattern.finditer(sink))
parser_mapping_pattern = re.compile(r'if\("([^"]+)"\.equals\(t\)\)return "([^"]+)";')
parser_mappings = dict(parser_mapping_pattern.findall(parser))
producer_required_pattern = re.compile(r'if\("([^"]+)"\.equals\(type\)\)return new String\[\]\{([^}]+)\};')
producer_required = {event: set(re.findall(r'"([^"]+)"', fields)) for event, fields in producer_required_pattern.findall(producer)}
if len(registrations) != 7:
    fail(f"expected 7 confirmed source-table registrations, found {len(registrations)}")

seen_types = set()
for match in registrations:
    event_type, table, column_csv, required_csv = match.groups()
    if event_type in seen_types:
        fail(f"duplicate event type registration: {event_type}")
    seen_types.add(event_type)

    marker = f'CREATE TABLE "jl_data01"."{table}"'
    start = ddl.find(marker)
    if start < 0:
        fail(f"{event_type}: physical table DDL not found: {table}")
    end = ddl.find("\n;", start)
    if end < 0:
        fail(f"{event_type}: could not find end of CREATE TABLE block: {table}")
    block = ddl[start:end]
    ddl_columns = set(re.findall(r'^\s*"([^"]+)"\s+', block, re.MULTILINE))

    columns = column_csv.split(",")
    required = required_csv.split(",")
    if len(columns) != len(set(columns)):
        fail(f"{event_type}: duplicate whitelist column")
    missing = sorted(set(columns) - ddl_columns)
    if missing:
        fail(f"{event_type}: whitelist columns absent from {table}: {missing}")
    if not set(required).issubset(set(columns)):
        fail(f"{event_type}: required columns missing from whitelist: {sorted(set(required)-set(columns))}")
    if not set(required).issubset(ddl_columns):
        fail(f"{event_type}: required columns absent from physical DDL: {sorted(set(required)-ddl_columns)}")
    if parser_mappings.get(event_type) != table:
        fail(f"{event_type}: parser maps to {parser_mappings.get(event_type)!r}, expected {table!r}")
    if not set(required).issubset(producer_required.get(event_type, set())):
        fail(f"{event_type}: sink-required fields are not guaranteed by simulator payload: {sorted(set(required)-producer_required.get(event_type, set()))}")

    print(f"OK {event_type}: {table} ({len(columns)} whitelisted columns, {len(required)} required)")

if "ServiceAreaCapture" in seen_types:
    fail("ServiceAreaCapture must remain excluded until its IoTDA source mapping is confirmed")
if '"UNMAPPED_SERVICE_AREA_SOURCE"' not in parser:
    fail("parser must retain explicit unmapped ServiceAreaCapture source marker")

print("PASS: seven simulator sink mappings match physical DDL; ServiceAreaCapture remains unmapped.")
