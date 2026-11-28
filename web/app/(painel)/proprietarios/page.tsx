import type { Metadata } from "next";
import ProprietariosView from "@/components/proprietarios/ProprietariosView";

export const metadata: Metadata = {
  title: "Proprietários | Angario",
};

export default function Pagina() {
  return <ProprietariosView />;
}
