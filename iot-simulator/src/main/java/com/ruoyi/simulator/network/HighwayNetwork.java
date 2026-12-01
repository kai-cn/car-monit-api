package com.ruoyi.simulator.network;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.PriorityQueue;

/** 高速路网图，负责节点、双向边与 Dijkstra 路径计算。 */
public class HighwayNetwork {

    private final Map<String, HighwayNode> nodes = new LinkedHashMap<>();
    private final Map<String, List<HighwayEdge>> adjacency = new HashMap<>();

    public void addNode(HighwayNode node) {
        if (node == null || node.getId() == null) {
            throw new IllegalArgumentException("节点或节点 ID 不能为空");
        }
        nodes.put(node.getId(), node);
        if (!adjacency.containsKey(node.getId())) {
            adjacency.put(node.getId(), new ArrayList<>());
        }
    }

    public void addBidirectionalEdge(String from, String to, double km) {
        if (!nodes.containsKey(from)) {
            throw new IllegalArgumentException("边起点不存在: " + from);
        }
        if (!nodes.containsKey(to)) {
            throw new IllegalArgumentException("边终点不存在: " + to);
        }
        if (km < 0) {
            throw new IllegalArgumentException("边长度不能为负: " + km);
        }
        adjacency.get(from).add(new HighwayEdge(from, to, km));
        adjacency.get(to).add(new HighwayEdge(to, from, km));
    }

    public HighwayNode getNode(String id) {
        return nodes.get(id);
    }

    public List<HighwayNode> getNodes() {
        return new ArrayList<>(nodes.values());
    }

    public List<HighwayNode> getGantries() {
        List<HighwayNode> result = new ArrayList<>();
        for (HighwayNode node : nodes.values()) {
            if (node.getType() == NodeType.GANTRY) {
                result.add(node);
            }
        }
        return result;
    }

    public List<HighwayNode> getStations() {
        List<HighwayNode> result = new ArrayList<>();
        for (HighwayNode node : nodes.values()) {
            if (node.getType() == NodeType.STATION) {
                result.add(node);
            }
        }
        return result;
    }

    /**
     * 使用 Dijkstra 计算最短里程路径。
     *
     * @return 不可达时返回 null
     */
    public Route route(String fromNodeId, String toNodeId) {
        if (fromNodeId == null || toNodeId == null
                || !nodes.containsKey(fromNodeId) || !nodes.containsKey(toNodeId)) {
            return null;
        }
        if (fromNodeId.equals(toNodeId)) {
            Route route = new Route(Collections.singletonList(nodes.get(fromNodeId)),
                    Collections.<HighwayEdge>emptyList(), 0.0);
            return route;
        }

        Map<String, Double> dist = new HashMap<>();
        Map<String, String> prevNode = new HashMap<>();
        Map<String, HighwayEdge> prevEdge = new HashMap<>();
        final Map<String, Integer> settled = new HashMap<>();

        dist.put(fromNodeId, 0.0);
        PriorityQueue<PathCandidate> queue = new PriorityQueue<>();
        queue.add(new PathCandidate(fromNodeId, 0.0));

        while (!queue.isEmpty()) {
            PathCandidate candidate = queue.poll();
            if (settled.containsKey(candidate.nodeId)) {
                continue;
            }
            settled.put(candidate.nodeId, 1);
            if (candidate.nodeId.equals(toNodeId)) {
                break;
            }
            List<HighwayEdge> edges = adjacency.get(candidate.nodeId);
            if (edges == null) {
                continue;
            }
            for (HighwayEdge edge : edges) {
                if (settled.containsKey(edge.getTo())) {
                    continue;
                }
                double next = candidate.distance + edge.getKm();
                Double current = dist.get(edge.getTo());
                if (current == null || next < current) {
                    dist.put(edge.getTo(), next);
                    prevNode.put(edge.getTo(), candidate.nodeId);
                    prevEdge.put(edge.getTo(), edge);
                    queue.add(new PathCandidate(edge.getTo(), next));
                }
            }
        }

        if (!dist.containsKey(toNodeId)) {
            return null;
        }
        List<HighwayNode> pathNodes = new ArrayList<>();
        List<HighwayEdge> pathEdges = new ArrayList<>();
        String cursor = toNodeId;
        while (cursor != null) {
            pathNodes.add(nodes.get(cursor));
            HighwayEdge edge = prevEdge.get(cursor);
            if (edge != null) {
                pathEdges.add(edge);
            }
            if (cursor.equals(fromNodeId)) {
                break;
            }
            cursor = prevNode.get(cursor);
        }
        Collections.reverse(pathNodes);
        Collections.reverse(pathEdges);
        return new Route(pathNodes, pathEdges, dist.get(toNodeId));
    }

    /** Dijkstra 路径结果。 */
    public static class Route {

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

        /** 路径中按顺序排列的门架节点。 */
        public List<HighwayNode> gantries() {
            List<HighwayNode> result = new ArrayList<>();
            for (HighwayNode node : nodes) {
                if (node.getType() == NodeType.GANTRY) {
                    result.add(node);
                }
            }
            return result;
        }
    }

    private static final class PathCandidate implements Comparable<PathCandidate> {
        private final String nodeId;
        private final double distance;

        private PathCandidate(String nodeId, double distance) {
            this.nodeId = nodeId;
            this.distance = distance;
        }

        @Override
        public int compareTo(PathCandidate other) {
            return Double.compare(this.distance, other.distance);
        }
    }
}
