package com.ruoyi.base.flink.mapping;

import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.normalize.PlateNormalizer;
import com.ruoyi.base.flink.normalize.TimeNormalizer;
import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Locale;

@Data
public class SourceFieldMapping implements Serializable {
    private static final long serialVersionUID = 1L;

    private String stateType;
    private int priority;
    private boolean enabled = true;
    private List<String> sourceTables = new ArrayList<>();
    private List<String> timeFields = new ArrayList<>();
    private List<String> plateFields = new ArrayList<>();
    private List<String> idFields = new ArrayList<>();
    private List<String> locationFields = new ArrayList<>();
    private String locationPrefix = "";
    private Boolean defaultDirection;
    private List<String> payloadFields = new ArrayList<>();

    public boolean matchesTable(String table) {
        if (table == null || sourceTables.isEmpty()) {
            return false;
        }
        String normalized = table.trim();
        int dot = normalized.lastIndexOf('.');
        if (dot >= 0) {
            normalized = normalized.substring(dot + 1);
        }
        for (String candidate : sourceTables) {
            if (candidate.equalsIgnoreCase(normalized)) {
                return true;
            }
        }
        return false;
    }

    public String firstString(JSONObject data, List<String> fields) {
        if (data == null) {
            return null;
        }
        for (String field : fields) {
            Object value = data.get(field);
            if (value != null) {
                String text = String.valueOf(value).trim();
                if (!text.isEmpty() && !"null".equalsIgnoreCase(text)) {
                    return text;
                }
            }
        }
        return null;
    }

    public long firstTime(JSONObject data) {
        if (data == null) {
            return -1L;
        }
        for (String field : timeFields) {
            Object value = data.get(field);
            if (value == null) {
                continue;
            }
            long parsed = TimeNormalizer.parse(value);
            if (parsed > 0) {
                return parsed;
            }
        }
        return -1L;
    }

    public String extractPlateRaw(JSONObject data) {
        return firstString(data, plateFields);
    }

    public String extractSourceKey(JSONObject data) {
        return firstString(data, idFields);
    }

    public String extractLocation(JSONObject data) {
        String raw = firstString(data, locationFields);
        if (raw == null || raw.isEmpty()) {
            return null;
        }
        String prefix = locationPrefix == null ? "" : locationPrefix;
        return raw.startsWith(prefix) || raw.contains(":") ? raw : prefix + raw;
    }

    public Boolean extractDirection(JSONObject data) {
        return defaultDirection;
    }

    public void fillPayload(JSONObject data, java.util.Map<String, String> target) {
        if (data == null) {
            return;
        }
        for (String field : payloadFields) {
            Object value = data.get(field);
            if (value != null) {
                String text = String.valueOf(value).trim();
                if (!text.isEmpty() && !"null".equalsIgnoreCase(text)) {
                    target.put(field, text);
                }
            }
        }
    }

    public PlateNormalizer.Result extractPlate(JSONObject data, boolean includeColorInKey) {
        return PlateNormalizer.normalize(extractPlateRaw(data), includeColorInKey);
    }

    public static SourceFieldMapping of(String stateType, int priority, String[] tables,
                                        String[] timeFields, String[] plateFields,
                                        String[] idFields, String[] locationFields,
                                        String locationPrefix, Boolean defaultDirection,
                                        String[] payloadFields) {
        SourceFieldMapping mapping = new SourceFieldMapping();
        mapping.setStateType(stateType);
        mapping.setPriority(priority);
        mapping.setSourceTables(new ArrayList<>(Arrays.asList(tables)));
        mapping.setTimeFields(new ArrayList<>(Arrays.asList(timeFields)));
        mapping.setPlateFields(new ArrayList<>(Arrays.asList(plateFields)));
        mapping.setIdFields(new ArrayList<>(Arrays.asList(idFields)));
        mapping.setLocationFields(new ArrayList<>(Arrays.asList(locationFields)));
        mapping.setLocationPrefix(locationPrefix);
        mapping.setDefaultDirection(defaultDirection);
        mapping.setPayloadFields(new ArrayList<>(Arrays.asList(payloadFields)));
        return mapping;
    }

    public static SourceFieldMapping disabled(String stateType, int priority) {
        SourceFieldMapping mapping = new SourceFieldMapping();
        mapping.setStateType(stateType);
        mapping.setPriority(priority);
        mapping.setEnabled(false);
        mapping.setSourceTables(Collections.emptyList());
        mapping.setTimeFields(Collections.emptyList());
        mapping.setPlateFields(Collections.emptyList());
        mapping.setIdFields(Collections.emptyList());
        mapping.setLocationFields(Collections.emptyList());
        mapping.setPayloadFields(Collections.emptyList());
        return mapping;
    }

    public String normalizedStateType() {
        return stateType == null ? "" : stateType.trim();
    }

    public String key() {
        return normalizedStateType().toUpperCase(Locale.ROOT);
    }
}
