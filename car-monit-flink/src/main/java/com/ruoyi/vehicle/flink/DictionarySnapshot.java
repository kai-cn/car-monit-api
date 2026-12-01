package com.ruoyi.vehicle.flink;
import java.io.Serializable;import java.util.HashMap;import java.util.Map;
public class DictionarySnapshot implements Serializable{private static final long serialVersionUID=1L;public long version;public Map<String,LocationInfo>locations=new HashMap<String,LocationInfo>();public DictionarySnapshot(){}}
