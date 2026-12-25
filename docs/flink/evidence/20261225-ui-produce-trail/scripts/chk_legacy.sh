#!/usr/bin/env bash
K=$(docker exec redis-single redis-cli --raw KEYS 'trail:*' | grep -v '^trail:live' | head -1)
echo "legacy key=$K"
V=$(docker exec redis-single redis-cli --raw GET "$K")
echo "head=[${V:0:200}]"
