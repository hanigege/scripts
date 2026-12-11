// FlClash 分流脚本（自写版）
// 用法：工具 → 进阶配置 → 脚本 → 添加，粘贴本文件内容，
// 在订阅覆写里点选本脚本，重启连接。
// 节点名不用改：只有一个节点时自动认定；多个节点时在
// 「回家」分组里手动选一次即可，之后会记住选择。

const main = (config) => {
  // 内网网段：默认全部私有网段都走回家节点，任何家里内网段
  // 都不用改。知道自家网段的可以改成自家的，如 ["10.20.20.0/24"]，
  // 这样在别人 WiFi 下访问对方局域网设备不受影响。
  const HOME_CIDRS = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"];
  // 家里 DNS（如网关地址），填了才能解析内网域名，不需要留空
  const HOME_DNS = "";

  const proxies = Array.isArray(config["proxies"]) ? config["proxies"] : [];
  const names = proxies.filter((p) => p && p.name).map((p) => p.name);
  if (names.length === 0) return config;

  // 目标：单节点直接用它；多节点建一个可选分组，不锁节点名
  let target;
  if (names.length === 1) {
    target = names[0];
    config["proxy-groups"] = [];
  } else {
    target = "回家";
    config["proxy-groups"] = [
      { name: "回家", type: "select", proxies: names.slice() },
    ];
  }

  // 分流：内网走回家，国内直连，其余走回家
  const rules = [];
  HOME_CIDRS.forEach((c) => rules.push("IP-CIDR," + c + "," + target + ",no-resolve"));
  rules.push(
    "DOMAIN-SUFFIX,lan," + target,
    "DOMAIN-SUFFIX,local," + target,
    "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "GEOSITE,cn,DIRECT",
    "GEOIP,cn,DIRECT,no-resolve",
    "MATCH," + target
  );
  config["rules"] = rules;
  delete config["rule-providers"];

  config["mode"] = "rule";
  config["ipv6"] = false;
  config["allow-lan"] = false;
  config["profile"] = { "store-selected": true, "store-fake-ip": true };

  // DNS：国内域名国内解析，国外域名经代理解析，内网域名问家里
  const policy = {
    "geosite:cn": [
      "https://dns.alidns.com/dns-query#DIRECT",
      "https://doh.pub/dns-query#DIRECT",
    ],
    "geolocation-!cn": [
      "https://cloudflare-dns.com/dns-query#RULES",
      "https://dns.google/dns-query#RULES",
    ],
  };
  if (HOME_DNS) policy["geosite:private"] = [HOME_DNS + "#" + target];

  config["dns"] = {
    enable: true,
    listen: "127.0.0.1:1053",
    ipv6: false,
    "respect-rules": true,
    "enhanced-mode": "fake-ip",
    "fake-ip-range": "198.18.0.1/16",
    "fake-ip-filter": ["+.lan", "+.local", "+.localhost", "+.home.arpa"],
    "default-nameserver": ["223.5.5.5", "119.29.29.29"],
    nameserver: [
      "https://cloudflare-dns.com/dns-query#RULES",
      "https://dns.google/dns-query#RULES",
    ],
    "nameserver-policy": policy,
    "proxy-server-nameserver": [
      "https://dns.alidns.com/dns-query#DIRECT",
      "https://doh.pub/dns-query#DIRECT",
    ],
  };

  return config;
};
