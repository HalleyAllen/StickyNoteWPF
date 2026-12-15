import { SyncData } from 'core.model';

// Matches Shared/ISyncTransport.cs. Versions belong to the receiving device;
// callers must return them verbatim, rather than recreate a .NET JSON hash.
export class TransportSnapshot {
  version: string = '';
  data: SyncData = new SyncData();
}

export interface SyncTransport {
  pair?(): Promise<TransportSnapshot>;
  read(): Promise<TransportSnapshot>;
  write(data: SyncData, expectedVersion: string): Promise<string>;
  close(): void;
}
