with Stabbypossum_Server_Config;

package Stabbypossum_Signing_Keystore is

   -- Phase 3 of the keystore hardening work: each user's ActivityPub
   -- signing private key moves from a plaintext key.json into an
   -- AES-256 encrypted keystoreada wallet, unlocked by the per-user
   -- wallet password derived in Stabbypossum_Keystore. Only the private key
   -- lives in the wallet -- the public key is not secret and stays in
   -- user.json, so routine profile loads (Open_User, called on nearly
   -- every request) never pay the wallet's PBKDF2 unlock cost, only
   -- actual signing and key export/import do.

   function Wallet_Exists
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return Boolean;

   function Create_Wallet
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Secret : String) return Boolean;
   -- Creates the user's wallet and stores Secret (the PEM private key)
   -- under the "secret" entry. Used both for brand-new users and while
   -- migrating an existing key.json. The physical wallet location is a
   -- private decision of Stabbypossum_Keystore_IO.

   function Verify_Wallet
     (Config          : Stabbypossum_Server_Config.Server_Config;
      UID             : String;
      Expected_Secret : String) return Boolean;
   -- Reads through the dedicated keystore abstraction and checks that the
   -- stored "secret" entry matches Expected_Secret. Used right after
   -- Create_Wallet during migration, before the old key.json is retired.

   function Replace_Wallet
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Secret : String) return Boolean;
   -- Deliberately overwrites any existing wallet with a new one holding
   -- Secret -- for the identity-resettling UI flow, where a user
   -- intentionally imports a different key pair (e.g. restoring a saved
   -- backup). The helper invalidates its cached open handle first, so
   -- Secret_Key never serves stale key material after a replace.

   function Secret_Key
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return String;
   -- The runtime accessor: returns "" if no wallet exists or it cannot
   -- be unlocked. Callers must treat "" as a hard failure. Wallets are
   -- opened once and kept open by the dedicated keystore I/O helper so
   -- repeated calls do not repeatedly pay PBKDF2's unlock cost. Physical
   -- wallet paths and handle lifecycle are private to that helper.

end Stabbypossum_Signing_Keystore;
