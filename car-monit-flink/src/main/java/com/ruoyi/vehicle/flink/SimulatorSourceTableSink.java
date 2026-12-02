package com.ruoyi.vehicle.flink;

import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import org.apache.flink.streaming.api.checkpoint.CheckpointedFunction;
import org.apache.flink.runtime.state.FunctionInitializationContext;
import org.apache.flink.runtime.state.FunctionSnapshotContext;

import java.math.BigDecimal;
import java.sql.*;
import java.time.*;
import java.util.*;

/**
 * Explicitly opt-in simulator-only sink for physical source-table E2E tests.
 * It never accepts production sourceSystem values and uses a transactional
 * ledger because several source tables have no declared unique constraint.
 */
public class SimulatorSourceTableSink extends RichSinkFunction<TrafficEvent> implements CheckpointedFunction {
    private static final String SCHEMA = "jl_data01";
    private static final int FLUSH_SIZE = 500;
    private static final Map<String, String> TABLES = new HashMap<String, String>();
    private static final Map<String, String[]> COLUMNS = new HashMap<String, String[]>();
    private static final Map<String, String[]> REQUIRED = new HashMap<String, String[]>();
    static {
        register("GantryCapture", "ods_rt_szdn_snapshot_flow_addcode",
            "big_id,datasource,deviceid,gantrycode,gantryname,roadcode,roadname,sectioncode,sectionname,tollcode,tollname,orgcode,orgname,direction,pileno,lon,lat,deviceip,snapshottimeunix,snapshottime,receivedtimeunix,receivedtime,platenumber,datauuid",
            "big_id,snapshottime,platenumber");
        register("BorderWeighingCapture", "ods_szdn_province_border_vehicle_weight_newstructure",
            "dataSource,dataType,plateNo,siteId,location,driveNo,plateColor,plateColorCode,plateType,plateTypeCode,vehicleColor,vehicleColorCode,vehicleType,vehicleTypeCode,vehicleSpeed,isOverweight,axleNum,overWeight,vehicleWeight,limitWeight,checkTimeUnix,checkTime,axleModel,loadRate,axleArray,weighingImagesArry,load_time,grade_level,datauuid",
            "datauuid,plateNo,checkTime");
        register("ProvCapture", "ods_rt_szdn_snapshot_flow_provcapture_addcode",
            "deviceip,tailcapturetimeunix,tailcapturetime,headcapturetimeunix,headcapturetime,sidecapturetimeunix,sidecapturetime,guid,tailplatenumber,platenumber,datasource",
            "guid,headcapturetime,platenumber");
        register("StationCapture", "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
            "datasource,deviceid,deviceip,tollcode,tollname,snapshottimeunix,snapshottime,receivedtimeunix,receivedtime,platenumber,datauuid",
            "datauuid,snapshottime,platenumber");
        register("FeeRecord", "ods_lwzxsfsj_fee_records_01",
            "big_id,vehicleplate,transtime,gantryid,entime,passid,transno,transtype,fee,payfee,transfee",
            "big_id,vehicleplate,transtime");
        register("FeeStationEnter", "ods_lwzxsfsj_fee_station_enter_01",
            "cardid,electricalpercentage,enaxlecount,entime,entolllanehex,entolllaneid,entollstationid,enweight,id,identifyvehicleid,lanetype,mediatype,operationmedia,params,passid,receivetime,shift,signstatus,specialtype,tac,terminalno,terminaltransno,transfee,transtype,vcount,vehicleclass,vehicleid,vehiclesign,vehiclesignid,vehicletype,load_time,grade_level,cid",
            "id,passid,entime,identifyvehicleid");
        register("FeeStationExit", "ods_lwzxsfsj_fee_station_exit_01",
            "big_id,actualfeeclass,axlecount,discountfee,electricalpercentage,enaxlecount,entime,entolllanehex,entolllaneid,entollstationid,entollstationname,envehicleclass,envehicleid,envehicletype,enweight,extime,extolllaneid,extollstationid,extollstationname,exvehicleclass,exvehicleid,exvehicletype,exweight,fee,id,identifyvehicleid,params,passid,payfee,receivetime,transfee,transtype,load_time,grade_level,cid",
            "big_id,entime,extime,exvehicleid");
    }

    private final String url, user, password, driver;
    private transient Connection connection;
    private transient PreparedStatement ledger;
    private transient Map<String, PreparedStatement> inserts;
    private transient Map<String, Map<String, Integer>> sqlTypes;
    private transient int pending;

    public SimulatorSourceTableSink(String url, String user, String password, String driver) {
        this.url = url; this.user = user; this.password = password; this.driver = driver;
    }

    private static void register(String type, String table, String columns, String required) {
        TABLES.put(type, table);
        COLUMNS.put(type, columns.split(","));
        REQUIRED.put(type, required.split(","));
    }

    @Override public void open(Configuration parameters) throws Exception {
        Class.forName(driver);
        connection = DriverManager.getConnection(url, user, password);
        connection.setAutoCommit(false);
        ledger = connection.prepareStatement(
            "INSERT INTO jl_data01.iot_simulator_source_write_ledger(source_system,state_type,event_id,source_table) " +
            "VALUES (?,?,?,?) ON CONFLICT(source_system,state_type,event_id) DO NOTHING");
        inserts = new HashMap<String, PreparedStatement>();
        sqlTypes = new HashMap<String, Map<String, Integer>>();
        for (String type : TABLES.keySet()) prepareInsert(type);
    }

    private void prepareInsert(String type) throws Exception {
        String table = TABLES.get(type);
        Map<String, Integer> types = new HashMap<String, Integer>();
        DatabaseMetaData metadata = connection.getMetaData();
        ResultSet rs = metadata.getColumns(null, SCHEMA, table, null);
        try {
            while (rs.next()) types.put(rs.getString("COLUMN_NAME"), rs.getInt("DATA_TYPE"));
        } finally { rs.close(); }
        if (types.isEmpty()) throw new SQLException("Source table not found in catalog: " + SCHEMA + "." + table);
        List<String> columns = new ArrayList<String>();
        for (String column : COLUMNS.get(type)) {
            if (!types.containsKey(column)) throw new SQLException("DDL drift: missing " + table + "." + column);
            columns.add(column);
        }
        StringBuilder sql = new StringBuilder("INSERT INTO ").append(SCHEMA).append(".").append(table).append("(");
        StringBuilder values = new StringBuilder(" VALUES (");
        for (int i = 0; i < columns.size(); i++) {
            if (i > 0) { sql.append(","); values.append(","); }
            sql.append('"').append(columns.get(i)).append('"');
            values.append("?");
        }
        sql.append(")").append(values).append(")");
        inserts.put(type, connection.prepareStatement(sql.toString()));
        sqlTypes.put(type, types);
    }

    @Override public void invoke(TrafficEvent event, Context context) throws Exception {
        if (!"IOTDA_SIMULATOR".equals(event.sourceSystem))
            throw new IllegalArgumentException("Simulator source sink rejected non-simulator sourceSystem");
        String table = TABLES.get(event.stateType);
        if (table == null) throw new IllegalArgumentException("No physical source table mapping for " + event.stateType);
        if (event.eventId == null || event.eventId.trim().isEmpty())
            throw new IllegalArgumentException("Simulator eventId is required for idempotent source landing");
        Map<String, Object> payload = event.payload == null ? Collections.<String, Object>emptyMap() : event.payload;
        for (String required : REQUIRED.get(event.stateType)) {
            Object value = payload.get(required);
            if (value == null || (value instanceof String && ((String) value).trim().isEmpty()))
                throw new IllegalArgumentException("Missing required source column " + required + " for " + event.stateType);
        }

        ledger.setString(1, event.sourceSystem);
        ledger.setString(2, event.stateType);
        ledger.setString(3, event.eventId);
        ledger.setString(4, table);
        int inserted = ledger.executeUpdate();
        if (inserted == 1) {
            PreparedStatement target = inserts.get(event.stateType);
            Map<String, Integer> types = sqlTypes.get(event.stateType);
            int index = 1;
            for (String column : COLUMNS.get(event.stateType)) {
                Object value = payload.get(column);
                bind(target, index++, types.get(column), value);
            }
            target.addBatch();
        }
        if (++pending >= FLUSH_SIZE) flush();
    }

    @Override public void initializeState(FunctionInitializationContext context) throws Exception { }

    @Override public void snapshotState(FunctionSnapshotContext context) throws Exception { flush(); }

    private void bind(PreparedStatement statement, int index, int sqlType, Object value) throws Exception {
        if (value == null) { statement.setNull(index, sqlType); return; }
        if (sqlType == Types.TIMESTAMP || sqlType == Types.TIMESTAMP_WITH_TIMEZONE) {
            statement.setTimestamp(index, timestamp(value.toString()));
        } else if (sqlType == Types.SMALLINT) {
            statement.setShort(index, value instanceof Number ? ((Number)value).shortValue() : Short.parseShort(value.toString()));
        } else if (sqlType == Types.INTEGER) {
            statement.setInt(index, value instanceof Number ? ((Number)value).intValue() : Integer.parseInt(value.toString()));
        } else if (sqlType == Types.BIGINT) {
            statement.setLong(index, value instanceof Number ? ((Number)value).longValue() : Long.parseLong(value.toString()));
        } else if (sqlType == Types.NUMERIC || sqlType == Types.DECIMAL) {
            statement.setBigDecimal(index, value instanceof BigDecimal ? (BigDecimal)value : new BigDecimal(value.toString()));
        } else if (sqlType == Types.DOUBLE || sqlType == Types.FLOAT || sqlType == Types.REAL) {
            statement.setDouble(index, value instanceof Number ? ((Number)value).doubleValue() : Double.parseDouble(value.toString()));
        } else {
            statement.setString(index, value.toString());
        }
    }

    private Timestamp timestamp(String value) {
        try { return Timestamp.from(Instant.parse(value)); } catch (Exception ignored) { }
        try { return Timestamp.from(OffsetDateTime.parse(value).toInstant()); } catch (Exception ignored) { }
        try { return Timestamp.valueOf(LocalDateTime.parse(value.replace(' ', 'T'))); } catch (Exception ignored) { }
        throw new IllegalArgumentException("Unsupported timestamp: " + value);
    }

    private void flush() throws Exception {
        if (pending == 0) return;
        try {
            for (PreparedStatement statement : inserts.values()) statement.executeBatch();
            connection.commit();
            pending = 0;
            for (PreparedStatement statement : inserts.values()) statement.clearBatch();
        } catch (Exception error) {
            connection.rollback();
            for (PreparedStatement statement : inserts.values()) statement.clearBatch();
            pending = 0;
            throw error;
        }
    }

    @Override public void close() throws Exception {
        Exception failure = null;
        try { flush(); } catch (Exception error) { failure = error; }
        try { if (ledger != null) ledger.close(); } catch (Exception error) { if (failure == null) failure = error; }
        if (inserts != null) for (PreparedStatement statement : inserts.values()) {
            try { statement.close(); } catch (Exception error) { if (failure == null) failure = error; }
        }
        try { if (connection != null) connection.close(); } catch (Exception error) { if (failure == null) failure = error; }
        if (failure != null) throw failure;
    }
}
