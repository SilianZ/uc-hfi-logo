import { wgslTurbopackRule } from "@vgpu/wgsl/next"
import type { NextConfig } from "next"

const nextConfig: NextConfig = {
  devIndicators: false,
  turbopack: {
    rules: {
      "*.wgsl": wgslTurbopackRule({ minify: true }),
    },
  },
}

export default nextConfig
