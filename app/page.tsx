import type { Metadata } from "next"

import { HfiStudio } from "@/components/hfi-studio"

export const metadata: Metadata = {
  title: "HFI — Light Study",
}

export default function Page() {
  return <HfiStudio />
}
