/**
 * Provider autentikasi: mengelola status sesi Supabase dan profil pengguna.
 *
 * Prinsip:
 * - Sesi dipulihkan saat halaman dimuat ulang (getSession + INITIAL_SESSION).
 * - Status sesi mengikuti `onAuthStateChange`, termasuk SIGNED_OUT dari
 *   refresh token yang kedaluwarsa (dipetakan sebagai "session-expired").
 * - Role diambil dari server (profiles) setiap kali sesi baru terbentuk;
 *   gagal verifikasi profil mengakhiri sesi frontend (fail closed).
 * - Role dibaca saat sesi terbentuk. Perubahan role di server baru terlihat
 *   setelah halaman dimuat ulang atau pengguna masuk kembali.
 */

import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";
import type { Session } from "@supabase/supabase-js";
import { AuthContext } from "./authContext";
import type {
  AppUser,
  AuthContextValue,
  AuthStatus,
  UnauthenticatedReason,
} from "./types";
import {
  getExistingSession,
  loginWithPassword,
  signOut,
  subscribeToAuthEvents,
} from "../services/authService";
import { fetchOwnProfile } from "../services/profileService";

const SESSION_EVENTS = new Set([
  "INITIAL_SESSION",
  "SIGNED_IN",
  "TOKEN_REFRESHED",
  "USER_UPDATED",
]);

export function AuthProvider({ children }: { children: ReactNode }) {
  const [status, setStatus] = useState<AuthStatus>("checking");
  const [user, setUser] = useState<AppUser | null>(null);
  const [unauthenticatedReason, setUnauthenticatedReason] =
    useState<UnauthenticatedReason>(null);

  // Ref berikut menyimpan nilai terbaru agar callback yang stabil (tanpa
  // dependency ke state) tetap melihat keadaan sekarang.
  const statusRef = useRef<AuthStatus>("checking");
  // Pemilik sesi terbaru yang diketahui; dipakai untuk membuang hasil
  // pengambilan profil yang sudah kedaluwarsa.
  const sessionUserIdRef = useRef<string | null>(null);
  const profileLoadedForRef = useRef<string | null>(null);
  const profileLoadRef = useRef<{
    userId: string;
    promise: Promise<void>;
  } | null>(null);
  const userInitiatedSignOutRef = useRef(false);
  const mountedRef = useRef(true);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const goUnauthenticated = useCallback(
    (reason: UnauthenticatedReason) => {
      sessionUserIdRef.current = null;
      profileLoadedForRef.current = null;
      statusRef.current = "unauthenticated";
      setUser(null);
      setStatus("unauthenticated");
      setUnauthenticatedReason(reason);
    },
    [],
  );

  const loadProfileFor = useCallback(
    (session: Session): Promise<void> => {
      const userId = session.user.id;

      const promise = (async () => {
        try {
          const profile = await fetchOwnProfile(userId);

          // Sesi sudah berganti selama pengambilan profil: abaikan hasil ini.
          if (!mountedRef.current || sessionUserIdRef.current !== userId) {
            return;
          }

          profileLoadedForRef.current = userId;
          statusRef.current = "authenticated";
          setUser({
            id: userId,
            email: session.user.email ?? null,
            fullName: profile.full_name,
            role: profile.role_code,
          });
          setStatus("authenticated");
          setUnauthenticatedReason(null);
        } catch {
          if (!mountedRef.current || sessionUserIdRef.current !== userId) {
            return;
          }

          // Gagal memverifikasi profil dari server: akhiri sesi frontend.
          userInitiatedSignOutRef.current = false;
          try {
            await signOut();
          } catch {
            // Sesi lokal tetap dibuang walaupun permintaan sign-out gagal.
          }

          if (!mountedRef.current) return;

          const currentUserId = sessionUserIdRef.current;
          if (currentUserId !== null && currentUserId !== userId) return;

          goUnauthenticated("profile-unavailable");
        } finally {
          if (profileLoadRef.current?.userId === userId) {
            profileLoadRef.current = null;
          }
        }
      })();

      profileLoadRef.current = { userId, promise };
      return promise;
    },
    [goUnauthenticated],
  );

  const applySession = useCallback(
    (session: Session | null): Promise<void> => {
      if (!session) {
        if (statusRef.current === "authenticated") {
          const userInitiated = userInitiatedSignOutRef.current;
          userInitiatedSignOutRef.current = false;
          goUnauthenticated(
            userInitiated ? "logged-out" : "session-expired",
          );
        } else if (statusRef.current === "checking") {
          goUnauthenticated(null);
        }
        return Promise.resolve();
      }

      const userId = session.user.id;
      sessionUserIdRef.current = userId;

      // Profil pengguna ini sudah termuat (mis. token diperbarui).
      if (
        statusRef.current === "authenticated" &&
        profileLoadedForRef.current === userId
      ) {
        return Promise.resolve();
      }

      // Pengambilan profil untuk pengguna ini sedang berjalan: tunggu yang sama
      // (getSession dan INITIAL_SESSION melaporkan sesi yang sama saat muat).
      if (profileLoadRef.current?.userId === userId) {
        return profileLoadRef.current.promise;
      }

      return loadProfileFor(session);
    },
    [goUnauthenticated, loadProfileFor],
  );

  useEffect(() => {
    const unsubscribe = subscribeToAuthEvents((event, session) => {
      if (event === "SIGNED_OUT") {
        const userInitiated = userInitiatedSignOutRef.current;
        userInitiatedSignOutRef.current = false;
        goUnauthenticated(userInitiated ? "logged-out" : "session-expired");
        return;
      }

      if (SESSION_EVENTS.has(event)) {
        void applySession(session);
      }
    });

    void (async () => {
      const session = await getExistingSession();
      if (!mountedRef.current) return;
      await applySession(session);
    })();

    return () => {
      unsubscribe();
    };
  }, [applySession, goUnauthenticated]);

  const login = useCallback(
    async (email: string, password: string) => {
      const session = await loginWithPassword(email, password);
      await applySession(session);
    },
    [applySession],
  );

  const logout = useCallback(async () => {
    userInitiatedSignOutRef.current = true;

    try {
      await signOut();
    } finally {
      if (!mountedRef.current) return;

      // supabase-js memancarkan SIGNED_OUT saat sesi masih ada; bila event
      // tidak datang (mis. sesi sudah tidak ada), status diatur di sini.
      if (statusRef.current !== "unauthenticated") {
        goUnauthenticated("logged-out");
      }
    }
  }, [goUnauthenticated]);

  const value: AuthContextValue = {
    status,
    user,
    unauthenticatedReason,
    login,
    logout,
  };

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}
