with Stabbypossum_Server_Config;

package Stabbypossum_Keystore is

   -- Phase 2 of the keystore hardening work: a single, per-installation
   -- master key that unlocks per-user wallet passwords by HMAC derivation.
   -- The master key is a server-generated random secret, never an admin
   -- or user password -- so a lost/weak account password can never expose
   -- key material, and rotating a user's login password never disturbs
   -- their wallet.

   function Master_Key_Path
     (Config : Stabbypossum_Server_Config.Server_Config) return String;

   function Ensure_Master_Key
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;
   -- Idempotent. Creates Master_Key_Path with 64 random hex characters
   -- (32 bytes from /dev/urandom, via Stabbypossum_Unpredictable_Token) if it
   -- does not already exist; leaves an existing file untouched. Safe to
   -- call from multiple tasks concurrently within the same process (the
   -- Stabbypossum_FS lock serializes them) and returns True either way a key
   -- ends up on disk, including when a concurrent writer created it first.
   -- Returns False only when no key exists on disk after the attempt.

   function Read_Master_Key
     (Config : Stabbypossum_Server_Config.Server_Config) return String;
   -- Returns "" if the master key file does not exist or cannot be read.
   -- Callers must treat "" as a hard failure -- never fall back to a
   -- predictable or empty key.

   function User_Wallet_Password
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return String;
   -- HMAC-SHA256(master_key, UID), hex-encoded. Returns "" if the master
   -- key is unavailable; callers must treat "" as a hard failure.

end Stabbypossum_Keystore;
