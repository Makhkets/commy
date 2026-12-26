/// A panel that groups two servers and supplies its own health-check URL.
const xrayWithBalancer = '''
{
  "remarks": "Lab",
  "routing": {
    "balancers": [
      {"tag": "pool", "selector": ["edge-"], "strategy": {"type": "random"}}
    ]
  },
  "observatory": {"probeURL": "https://ignored.example.test/status"},
  "outbounds": [
    {
      "tag": "edge-west", "protocol": "trojan",
      "settings": {"servers": [
        {"address": "west.example.test", "port": 443, "password": "demo"}
      ]}
    },
    {
      "tag": "edge-east", "protocol": "trojan",
      "settings": {"servers": [
        {"address": "east.example.test", "port": 443, "password": "demo"}
      ]}
    },
    {"tag": "direct", "protocol": "freedom"}
  ]
}
''';
