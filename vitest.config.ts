import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-pool-workers";
import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    projects: [
      {
        // Inside workerd, the runtime the Worker runs in, against local D1 and R2.
        plugins: [
          cloudflareTest(async () => ({
            wrangler: { configPath: "./wrangler.jsonc" },
            miniflare: {
              bindings: {
                TEST_MIGRATIONS: await readD1Migrations("./migrations"),
                MARK_SECRET: "a secret for the tests and nothing else",
              },
            },
          })),
        ],
        test: { name: "workers", include: ["test/workers/**/*.test.ts"], setupFiles: ["./test/support/migrate.ts"], testTimeout: 30_000 },
      },
      { test: { name: "node", environment: "node", include: ["test/node/**/*.test.ts"], testTimeout: 30_000 } },
    ],
  },
});
