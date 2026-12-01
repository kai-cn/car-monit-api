package com.ruoyi.vehicle.flink;
import java.io.Serializable;import java.math.BigDecimal;import java.util.Map;
public class LocationInfo implements Serializable{
 private static final long serialVersionUID=3L;public long version;public String locationName,standardCode,roadCode,roadName,sectionCode,sectionName,orgCode,orgName,devCode,devName,direction,pileNo,isVirtual,ipType,locationFlag;
 public BigDecimal longitude,latitude;public Map<String,Object>locationJson,gantryIpBO,stationIpBO;public LocationInfo(){}
 public void mergeGantry(LocationInfo x){if(x==null)return;devCode=x.devCode;devName=x.devName;if(longitude==null)longitude=x.longitude;if(latitude==null)latitude=x.latitude;if(blank(roadCode))roadCode=x.roadCode;if(blank(sectionCode))sectionCode=x.sectionCode;if(blank(pileNo))pileNo=x.pileNo;direction=x.direction;isVirtual=x.isVirtual;locationFlag="1";if(blank(ipType))ipType=x.ipType;gantryIpBO=x.gantryIpBO;}
 public void mergeStation(LocationInfo x){if(x==null)return;devCode=x.devCode;devName=x.devName;if(longitude==null)longitude=x.longitude;if(latitude==null)latitude=x.latitude;if(blank(roadCode))roadCode=x.roadCode;if(blank(sectionCode))sectionCode=x.sectionCode;locationFlag="1";if(blank(ipType))ipType=x.ipType;stationIpBO=x.stationIpBO;}
 private boolean blank(String s){return s==null||s.trim().isEmpty();}
}