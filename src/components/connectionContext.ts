import { createContext, useContext } from "react";
import type { ConnectionStatus } from "../services/statusService";

export interface ConnectionIndicator {
  browserOnline: boolean;
  status: ConnectionStatus;
  checkConnection: () => Promise<boolean>;
}

export const ConnectionIndicatorContext = createContext<ConnectionIndicator>({
  browserOnline: true,
  status: "online",
  checkConnection: async () => true,
});

export function useConnectionIndicator() {
  return useContext(ConnectionIndicatorContext);
}
