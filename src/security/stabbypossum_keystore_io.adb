with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;

with Keystore;
with Keystore.Files;

with Stabbypossum_FS;
with Stabbypossum_FS_Helpers;
with Stabbypossum_Path_Safety_Helpers;

package body Stabbypossum_Keystore_IO is
   use Ada.Strings.Unbounded;

   Max_Cached_Wallets : constant := 256;

   type Wallet_Access is access Keystore.Files.Wallet_File;
   procedure Free is new Ada.Unchecked_Deallocation
     (Keystore.Files.Wallet_File, Wallet_Access);

   type Cache_Slot is record
      Path   : Unbounded_String;
      Wallet : Wallet_Access;
   end record;

   type Slot_Array is array (1 .. Max_Cached_Wallets) of Cache_Slot;

   protected Wallet_Cache is
      procedure Find (Path : String; Found : out Wallet_Access);
      procedure Insert_If_Absent
        (Path      : String;
         Candidate : Wallet_Access;
         Result    : out Wallet_Access;
         Inserted  : out Boolean);
      procedure Invalidate (Path : String; Removed : out Wallet_Access);
   private
      Slots : Slot_Array;
      Count : Natural := 0;
   end Wallet_Cache;

   protected body Wallet_Cache is
      procedure Find (Path : String; Found : out Wallet_Access) is
      begin
         Found := null;
         for Index in 1 .. Count loop
            if To_String (Slots (Index).Path) = Path then
               Found := Slots (Index).Wallet;
               return;
            end if;
         end loop;
      end Find;

      procedure Insert_If_Absent
        (Path      : String;
         Candidate : Wallet_Access;
         Result    : out Wallet_Access;
         Inserted  : out Boolean) is
      begin
         Find (Path, Result);
         if Result /= null then
            Inserted := False;
            return;
         end if;

         if Count = Max_Cached_Wallets then
            --  Keep the operation available without growing process memory.
            --  The caller owns and closes this uncached handle.
            Result := Candidate;
            Inserted := False;
            return;
         end if;

         Count := Count + 1;
         Slots (Count).Path := To_Unbounded_String (Path);
         Slots (Count).Wallet := Candidate;
         Result := Candidate;
         Inserted := True;
      end Insert_If_Absent;

      procedure Invalidate (Path : String; Removed : out Wallet_Access) is
      begin
         Removed := null;
         for Index in 1 .. Count loop
            if To_String (Slots (Index).Path) = Path then
               Removed := Slots (Index).Wallet;
               Slots (Index) := Slots (Count);
               Slots (Count) :=
                 (Path => Null_Unbounded_String, Wallet => null);
               Count := Count - 1;
               return;
            end if;
         end loop;
      end Invalidate;
   end Wallet_Cache;

   function Wallet_Path (Base, Wallet_ID : String) return String is
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Wallet_Root : constant String :=
        Ada.Directories.Compose (User_Root, Wallet_ID);
   begin
      if not Stabbypossum_Path_Safety_Helpers.Is_Safe_Path_Component
        (Wallet_ID)
      then
         return "";
      end if;

      return Ada.Directories.Compose (Wallet_Root, "key.keystore");
   end Wallet_Path;

   procedure Close_And_Free (Wallet : in out Wallet_Access) is
      Locked : Boolean := False;
   begin
      if Wallet = null then
         return;
      end if;

      Stabbypossum_FS.Acquire_Keystore ("keystore-close");
      Locked := True;
      Wallet.Close;
      Stabbypossum_FS.Release_Keystore;
      Locked := False;
      Free (Wallet);
   exception
      when others =>
         if Locked then
            Stabbypossum_FS.Release_Keystore;
         end if;
         Free (Wallet);
   end Close_And_Free;

   function Cached_Wallet
     (Base      : String;
      Wallet_ID : String;
      Password  : String;
      Is_Cached : out Boolean) return Wallet_Access
   is
      Path   : constant String := Wallet_Path (Base, Wallet_ID);
      Cached : Wallet_Access;
   begin
      if Path = "" or else not Stabbypossum_FS.Path_Allowed (Base, Path) then
         raise Constraint_Error with "invalid keystore wallet identifier";
      end if;

      Wallet_Cache.Find (Path, Cached);
      if Cached /= null then
         Is_Cached := True;
         return Cached;
      end if;

      declare
         Candidate : Wallet_Access := new Keystore.Files.Wallet_File;
         Password_Key : constant Keystore.Secret_Key :=
           Keystore.Create (Password);
         Inserted : Boolean;
         Opened   : Boolean := False;
      begin
         for Attempt in 1 .. Stabbypossum_FS.IO_Attempts loop
            begin
               Candidate.Open (Password_Key, Path);
               Opened := True;
               exit;
            exception
               when Error : others =>
                  Stabbypossum_FS.Log_Retry
                    ("keystore-open", Path, Attempt,
                     Ada.Exceptions.Exception_Name (Error));
                  if not Stabbypossum_FS_Helpers.Retry_After_Failure
                    (Attempt, Stabbypossum_FS.IO_Attempts)
                  then
                     Free (Candidate);
                     Candidate := null;
                     raise;
                  end if;
                  delay Stabbypossum_FS.IO_Retry_Delay;
            end;
         end loop;

         if not Opened then
            Free (Candidate);
            Candidate := null;
            raise Program_Error with "keystore open retry exhausted";
         end if;

         Wallet_Cache.Insert_If_Absent
           (Path, Candidate, Cached, Inserted);
         if not Inserted then
            if Cached /= Candidate then
               Close_And_Free (Candidate);
            end if;
         end if;
         Is_Cached := Inserted or else Cached /= Candidate;
         return Cached;
      exception
         when others =>
            if Candidate /= null then
               Close_And_Free (Candidate);
            end if;
            raise;
      end;
   end Cached_Wallet;

   function Exists
     (Base      : String;
      Wallet_ID : String) return Boolean
   is
      Path : constant String := Wallet_Path (Base, Wallet_ID);
   begin
      return Path /= ""
        and then Stabbypossum_FS.Exists_Under (Base, Path);
   end Exists;

   function Create
     (Base      : String;
      Wallet_ID : String;
      Password  : String) return Boolean
   is
      Path : constant String := Wallet_Path (Base, Wallet_ID);
      Candidate : Wallet_Access := new Keystore.Files.Wallet_File;
      Password_Key : constant Keystore.Secret_Key := Keystore.Create (Password);
      Cached   : Wallet_Access;
      Inserted : Boolean;
      Locked   : Boolean := False;
   begin
      if Path = ""
        or else not Stabbypossum_FS.Path_Allowed (Base, Path)
        or else Stabbypossum_FS.Exists_Under (Base, Path)
      then
         Free (Candidate);
         return False;
      end if;

      Stabbypossum_FS.Acquire_Keystore ("keystore-create");
      Locked := True;
      Candidate.Create (Password_Key, Path);

      Wallet_Cache.Insert_If_Absent
        (Path, Candidate, Cached, Inserted);
      if not Inserted then
         Close_And_Free (Candidate);
      end if;
      Stabbypossum_FS.Release_Keystore;
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Locked then
            Stabbypossum_FS.Release_Keystore;
         end if;
         if Candidate /= null then
            Close_And_Free (Candidate);
         end if;
         Stabbypossum_FS.Log_Retry
           ("keystore-create", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Create;

   function Delete
     (Base      : String;
      Wallet_ID : String) return Boolean
   is
      Path    : constant String := Wallet_Path (Base, Wallet_ID);
      Removed : Wallet_Access;
      Result  : Boolean;
      Locked  : Boolean := False;
   begin
      if Path = "" or else not Stabbypossum_FS.Path_Allowed (Base, Path) then
         return False;
      end if;

      Stabbypossum_FS.Acquire_Keystore ("keystore-delete");
      Locked := True;
      Wallet_Cache.Invalidate (Path, Removed);
      Close_And_Free (Removed);
      Result := Stabbypossum_FS.Delete_Keystore_File_Under (Base, Path);
      Stabbypossum_FS.Release_Keystore;
      Locked := False;
      return Result;
   exception
      when Error : others =>
         if Locked then
            Stabbypossum_FS.Release_Keystore;
         end if;
         Stabbypossum_FS.Log_Retry
           ("keystore-delete", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Delete;

   function Add_Key_Value
     (Base      : String;
      Wallet_ID : String;
      Password  : String;
      Key       : String;
      Value     : String) return Boolean
   is
      Path   : constant String := Wallet_Path (Base, Wallet_ID);
      Wallet : Wallet_Access := null;
      Is_Cached : Boolean := False;
      Locked : Boolean := False;
   begin
      Stabbypossum_FS.Acquire_Keystore ("keystore-add-key-value");
      Locked := True;
      Wallet := Cached_Wallet (Base, Wallet_ID, Password, Is_Cached);
      Wallet.Add (Key, Value);
      if not Is_Cached then
         Close_And_Free (Wallet);
      end if;
      Stabbypossum_FS.Release_Keystore;
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Wallet /= null and then not Is_Cached then
            Close_And_Free (Wallet);
         end if;
         if Locked then
            Stabbypossum_FS.Release_Keystore;
         end if;
         Stabbypossum_FS.Log_Retry
           ("keystore-add-key-value", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Add_Key_Value;

   function Remove_Key_Value
     (Base      : String;
      Wallet_ID : String;
      Password  : String;
      Key       : String) return Boolean
   is
      Path   : constant String := Wallet_Path (Base, Wallet_ID);
      Wallet : Wallet_Access := null;
      Is_Cached : Boolean := False;
      Locked : Boolean := False;
   begin
      Stabbypossum_FS.Acquire_Keystore ("keystore-remove-key-value");
      Locked := True;
      Wallet := Cached_Wallet (Base, Wallet_ID, Password, Is_Cached);
      Wallet.Delete (Key);
      if not Is_Cached then
         Close_And_Free (Wallet);
      end if;
      Stabbypossum_FS.Release_Keystore;
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Wallet /= null and then not Is_Cached then
            Close_And_Free (Wallet);
         end if;
         if Locked then
            Stabbypossum_FS.Release_Keystore;
         end if;
         Stabbypossum_FS.Log_Retry
           ("keystore-remove-key-value", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Remove_Key_Value;

   function Read_Key_Value
     (Base      : String;
      Wallet_ID : String;
      Password  : String;
      Key       : String) return String
   is
      Path   : constant String := Wallet_Path (Base, Wallet_ID);
      Wallet : Wallet_Access := null;
      Is_Cached : Boolean := False;
      Locked : Boolean := False;
   begin
      Stabbypossum_FS.Acquire_Keystore ("keystore-read-key-value");
      Locked := True;
      Wallet := Cached_Wallet (Base, Wallet_ID, Password, Is_Cached);
      declare
         Value : constant String := Wallet.Get (Key);
      begin
         if not Is_Cached then
            Close_And_Free (Wallet);
         end if;
         Stabbypossum_FS.Release_Keystore;
         Locked := False;
         return Value;
      end;
   exception
      when Error : others =>
         if Wallet /= null and then not Is_Cached then
            Close_And_Free (Wallet);
         end if;
         if Locked then
            Stabbypossum_FS.Release_Keystore;
         end if;
         Stabbypossum_FS.Log_Retry
           ("keystore-read-key-value", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return "";
   end Read_Key_Value;
end Stabbypossum_Keystore_IO;
