import type { Metadata } from "next";
import type { ReactNode } from "react";
import { BookingProvider } from "@/components/booking/BookingProvider";
import { LocaleProvider } from "@/contexts/LocaleContext";
import "./globals.css";

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="th">
      <body>
        <LocaleProvider>
          <BookingProvider>{children}</BookingProvider>
        </LocaleProvider>
      </body>
    </html>
  );
}

export const metadata: Metadata = {
  title: {
    default: "JUFE CINEMA — Your Story. Your Cinema.",
    template: "%s | JUFE CINEMA",
  },
  description:
    "Discover movies, explore showtimes, choose your seats, and book movie tickets at JUFE CINEMA.",
  keywords: [
    "JUFE CINEMA",
    "cinema",
    "movie tickets",
    "movie booking",
    "showtimes",
  ],
  metadataBase: new URL(
    process.env.NEXT_PUBLIC_APP_URL ?? "http://localhost:3000"
  ),
  icons: {
    icon: "/images/logo/logo.png",
    shortcut: "/images/logo/logo.png",
    apple: "/images/logo/logo.png",
  },
  openGraph: {
  type: "website",
  siteName: "JUFE CINEMA",
  title: "JUFE CINEMA — Your Story. Your Cinema.",
  description:
    "Explore movies, check showtimes, and reserve your seats at JUFE CINEMA.",
},
};
