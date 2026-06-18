import { DiscoveryService } from './DiscoveryService';
import { TransferManager } from './TransferManager';

/*
 * Simple singleton service locator so both Index and ProgressPage
 * can share the same service instances.
 */
export const discoveryService: DiscoveryService = new DiscoveryService();
export const transferManager: TransferManager = new TransferManager();
