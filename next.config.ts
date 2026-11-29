import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // 운영 중인 빌드 파일을 건드리지 않고 별도 경로에서 검증할 수 있다.
  distDir: process.env.KAKAOGUI_BUILD_DIR || ".next",
  serverExternalPackages: ["better-sqlite3"],
  // 폰/외부 접속 허용
  // - Tailscale: 100.x.x.x / *.ts.net
  // - LAN: 192.168.x.x
  // - Bonjour mDNS: *.local
  allowedDevOrigins: [
    "100.90.114.109",
    "*.ts.net",
    "192.168.219.101",
    "192.168.*.*",
    "seungbeenui-macbookpro.local",
    "*.local",
  ],
};

export default nextConfig;
