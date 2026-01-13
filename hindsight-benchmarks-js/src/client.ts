/**
 * KurrentDB client configuration and setup.
 */

import { EventStoreDBClient } from "@eventstore/db-client";

/** Default connection string for local Docker instance */
const DEFAULT_CONNECTION_STRING =
  "esdb://localhost:2113?tls=false&keepAliveInterval=-1";

/** Create a KurrentDB client */
export function createClient(
  connectionString: string = DEFAULT_CONNECTION_STRING
): EventStoreDBClient {
  return EventStoreDBClient.connectionString(connectionString);
}

/** Get connection string from environment or default */
export function getConnectionString(): string {
  return process.env.KURRENTDB_URL ?? DEFAULT_CONNECTION_STRING;
}
