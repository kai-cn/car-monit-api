package com.ruoyi.simulator.network;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.PriorityQueue;

/**
 * 高速路网与最短路径（Dijkstra，权重=公里）。
 */
public class HighwayNetwork implements Serializable {

    private static final long serialVersionUID = 1L;

    private final Map<String, HighwayNode> nodes = new LinkedHashMap<>();
    private final Map<String, List<HighwayEdge>> adjacency = new HashMap<>();

    public void addNode(HighwayNode node) {
        nodes.put(node.getId(), node);
        adjacency.computeIfAbsent(node.getId(), k -> new ArrayList<>());
    }

    public void addEdge(String from, String to, double distanceKm) {
        requireNode(from);
        requireNode(to);
        if (distanceKm <= 0) {
            return;
        }
        adjacency.get(from).add(new HighwayEdge(from, to, distanceKm));
        adjacency.get(to).add(new HighwayEdge(to, from, distanceKm));
    }

    public HighwayNode node(String id) {
        return nodes.get(id);
    }

    public Collection<HighwayNode> allNodes() {
        return Collections.unmodifiableCollection(nodes.values());
    }

    public List<HighwayNode> stations() {
        List<HighwayNode> result = new ArrayList<>();
        for (HighwayNode node : nodes.values()) {
            if (node.isToll()) {
                result.add(node);
            }
        }
        return result;
    }

    public List<HighwayNode> gantries() {
        List<HighwayNode> result = new ArrayList<>();
        for (HighwayNode node : nodes.values()) {
            if (node.isGantry()) {
                result.add(node);
            }
        }
        return result;
    }

    public Route shortestPath(String fromId, String toId) {
        if (!nodes.containsKey(fromId) || !nodes.containsKey(toId)) {
            return null;
        }
        Map<String, Double> dist = new HashMap<>();
        Map<String, String> prev = new HashMap<>();
        for (String id : nodes.keySet()) {
            dist.put(id, Double.MAX_VALUE);
        }
        dist.put(fromId, 0.0);
        PriorityQueue<View> queue = new PriorityQueue<>(Comparator.comparingDouble(v -> v.distance));
        queue.add(new View(fromId, 0.0));
        while (!queue.isEmpty()) {
            View current = queue.poll();
            if (current.distance > dist.get(current.id) + 1e-9) {
                continue;
            }
            if (current.id.equals(toId)) {
                break;
            }
            for (HighwayEdge edge : adjacency.getOrDefault(current.id, Collections.emptyList())) {
                double next = current.distance + edge.getDistanceKm();
                if (next + 1e-9 < dist.get(edge.getTo())) {
                    dist.put(edge.getTo(), next);
                    prev.put(edge.getTo(), current.id);
                    queue.add(new View(edge.getTo(), next));
                }
            }
        }
        if (!prev.containsKey(toId) && !fromId.equals(toId)) {
            return null;
        }
        List<String> ids = new ArrayList<>();
        String cursor = toId;
        ids.add(cursor);
        while (!cursor.equals(fromId)) {
            cursor = prev.get(cursor);
            if (cursor == null) {
                return null;
            }
            ids.add(cursor);
        }
        Collections.reverse(ids);

        List<HighwayNode> routeNodes = new ArrayList<>();
        List<HighwayEdge> routeEdges = new ArrayList<>();
        for (String id : ids) {
            routeNodes.add(nodes.get(id));
        }
        for (int i = 0; i + 1 < ids.size(); i++) {
            HighwayEdge edge = findEdge(ids.get(i), ids.get(i + 1));
            if (edge == null) {
                edge = new HighwayEdge(ids.get(i), ids.get(i + 1),
                        haversine(routeNodes.get(i), routeNodes.get(i + 1)));
            }
            routeEdges.add(edge);
        }
        return new Route(routeNodes, routeEdges, dist.get(toId));
    }

    public static double haversine(HighwayNode a, HighwayNode b) {
        double lat1 = Math.toRadians(a.getLat());
        double lat2 = Math.toRadians(b.getLat());
        double dLat = lat2 - lat1;
        double dLon = Math.toRadians(b.getLon() - a.getLon());
        double h = Math.sin(dLat / 2) * Math.sin(dLat / 2)
                + Math.cos(lat1) * Math.cos(lat2) * Math.sin(dLon / 2) * Math.sin(dLon / 2);
        return 6371.0088 * 2 * Math.asin(Math.sqrt(h));
    }

    private HighwayEdge findEdge(String from, String to) {
        for (HighwayEdge edge : adjacency.getOrDefault(from, Collections.emptyList())) {
            if (edge.getTo().equals(to)) {
                return edge;
            }
        }
        return null;
    }

    private void requireNode(String id) {
        if (!nodes.containsKey(id)) {
            throw new IllegalArgumentException("路网节点不存在: " + id);
        }
    }

    private static class View {
        final String id;
        final double distance;

        View(String id, double distance) {
            this.id = id;
            this.distance = distance;
        }
    }

    /** 一条规划路线。 */
    public static class Route implements Serializable {
        private static final long serialVersionUID = 1L;
        private final List<HighwayNode> nodes;
        private final List<HighwayEdge> edges;
        private final double totalKm;

        public Route(List<HighwayNode> nodes, List<HighwayEdge> edges, double totalKm) {
            this.nodes = nodes;
            this.edges = edges;
            this.totalKm = totalKm;
        }

        public List<HighwayNode> getNodes() {
            return nodes;
        }

        public List<HighwayEdge> getEdges() {
            return edges;
        }

        public double getTotalKm() {
            return totalKm;
        }

        public List<HighwayNode> gantries() {
            List<HighwayNode> result = new ArrayList<>();
            for (HighwayNode node : nodes) {
                if (node.isGantry()) {
                    result.add(node);
                }
            }
            return result;
        }
    }
}
