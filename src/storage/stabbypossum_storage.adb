with Stabbypossum_Legacy_Fields;
with Stabbypossum_Purge;
with Ada.Characters.Handling;
with Ada.Calendar.Formatting;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Numerics.Discrete_Random;
with Ada.Strings;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;

with GNAT.MD5;
with GNAT.SHA256;

with Stabbypossum_Password_Hash;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Escaping_Helpers;
with Stabbypossum_Fetch_Pool;
with Stabbypossum_Email_Delivery;
with Stabbypossum_Dead_Instances;
with Stabbypossum_Delivery_Receipts;
with Stabbypossum_FS;
with Stabbypossum_Greeting_Helpers;
with Stabbypossum_Keystore;
with Stabbypossum_Keystore_IO;
with Stabbypossum_Local_Delivery;
with Stabbypossum_Local_Delivery_Purge;
with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Local_Timeline_Query;
with Stabbypossum_Log;
with Stabbypossum_Maildir_Names;
with Stabbypossum_Mail_From_Helpers;
with Stabbypossum_Number_Format_Helpers;
with Stabbypossum_OpenSSL_Handles;
with Stabbypossum_Notification_Ref_Helpers;
with Stabbypossum_Payload_Limits_Helpers;
with Stabbypossum_Policy_Levels;
with Stabbypossum_Purge_Helpers;
with Stabbypossum_Queue_Worker_Helpers;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Signing_Keystore;
with Stabbypossum_String_Helpers;
with Stabbypossum_Timeline_Helpers;
with Stabbypossum_URL_Helpers;
with Stabbypossum_HTTP_Out_Helpers;

with Interfaces;
with Interfaces.C;
with System;

package body Stabbypossum_Storage is
   use type Stabbypossum_JSON.Value_Kind;
   use Ada.Strings.Unbounded;

   protected Account_Block_Mutex is
      entry Acquire;
      procedure Release;
   private
      Busy : Boolean := False;
   end Account_Block_Mutex;

   protected body Account_Block_Mutex is
      entry Acquire when not Busy is
      begin
         Busy := True;
      end Acquire;

      procedure Release is
      begin
         Busy := False;
      end Release;
   end Account_Block_Mutex;
   use Stabbypossum_String_Helpers;
   use Stabbypossum_Timeline_Helpers;
   use type Ada.Calendar.Time;
   use type Interfaces.C.int;
   use type System.Address;
   use type Stabbypossum_Policy_Levels.Level;

   subtype Random_Value is Natural range 0 .. 16#7fff_ffff#;
   package Random_Nonce is new Ada.Numerics.Discrete_Random (Random_Value);
   package Line_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Natural,
      Element_Type => Unbounded_String);

   Generator : Random_Nonce.Generator;
   Last_Tid_Micros : Long_Long_Integer := -1;

   function Random_Hex return String;
   function Tid return String;
   function MD5_Hex (Value : String) return String;
   function Read_File (Path : String) return String;
   function Read_Text_Lines
     (Path          : String;
      Trim_Lines    : Boolean := True;
      Skip_Empty    : Boolean := True;
      Skip_Deleted  : Boolean := False;
      Maximum_Bytes : Natural := 0) return Line_Vectors.Vector;
   function Write_JSON_File
     (Path  : String;
      Value : Stabbypossum_JSON.Value;
      Overwrite : Boolean := False) return Boolean;
   function Write_Text_File (Path, Value : String) return Boolean;
   function JSON_String (Value : String) return String;
   function Delete_File_If_Exists (Path : String) return Boolean;
   function Cache_Path
     (User      : Stabbypossum_Storage.User;
      Cache_Dir : String;
      ID        : String) return String;
   function User_Cache_Del
     (User  : Stabbypossum_Storage.User;
      ID    : String;
      Cache : String) return Boolean;
   function Object_Path
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return String;
   function Object_Path_By_MD5
     (Config : Stabbypossum_Server_Config.Server_Config;
      MD5    : String) return String;

   package C renames Interfaces.C;

   EVP_PKEY_RSA : constant C.int := 6;
   EVP_PKEY_OP_KEYGEN : constant C.int := 2 ** 2;
   EVP_PKEY_CTRL_RSA_KEYGEN_BITS : constant C.int := 16#1000# + 3;

   function EVP_PKEY_CTX_New_Id
     (Id : C.int;
      Engine : System.Address) return System.Address
   with Import, Convention => C, External_Name => "EVP_PKEY_CTX_new_id";

   function EVP_PKEY_Keygen_Init (Ctx : System.Address) return C.int
   with Import, Convention => C, External_Name => "EVP_PKEY_keygen_init";

   function EVP_PKEY_CTX_Ctrl
     (Ctx     : System.Address;
      Keytype : C.int;
      Optype  : C.int;
      Cmd     : C.int;
      P1      : C.int;
      P2      : System.Address) return C.int
   with Import, Convention => C, External_Name => "EVP_PKEY_CTX_ctrl";

   function EVP_PKEY_Keygen
     (Ctx  : System.Address;
      PKey : access System.Address) return C.int
   with Import, Convention => C, External_Name => "EVP_PKEY_keygen";

   function PEM_Write_Bio_Private_Key
     (Bio    : System.Address;
      PKey   : System.Address;
      Cipher : System.Address;
      KStr   : System.Address;
      KLen   : C.int;
      Cb     : System.Address;
      U      : System.Address) return C.int
   with Import, Convention => C, External_Name => "PEM_write_bio_PrivateKey";

   function PEM_Write_Bio_Pubkey
     (Bio  : System.Address;
      PKey : System.Address) return C.int
   with Import, Convention => C, External_Name => "PEM_write_bio_PUBKEY";

   function Validate_UID (UID : String) return Boolean is
   begin
      if UID = "" then
         return False;
      end if;

      for Ch of UID loop
         if not (Ada.Characters.Handling.Is_Alphanumeric (Ch)
                 or else Ch = '_'
                 or else Ch = '-')
         then
            return False;
         end if;
      end loop;

      return True;
   end Validate_UID;

   function Hex8 (Value : Natural) return String is
   begin
      return Stabbypossum_Number_Format_Helpers.Hex8 (Value);
   end Hex8;

   function Hex10 (Value : Long_Long_Integer) return String is
   begin
      return Stabbypossum_Number_Format_Helpers.Hex10 (Value);
   end Hex10;

   function Random_Hex return String is
   begin
      return Hex8 (Random_Nonce.Random (Generator));
   end Random_Hex;

   function Zero_Pad
     (Value : Long_Long_Integer;
      Width : Positive) return String
   is
   begin
      return Stabbypossum_Number_Format_Helpers.Zero_Pad (Value, Width);
   end Zero_Pad;

   function Tid return String is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      Elapsed : constant Duration := Ada.Calendar.Clock - Epoch;
      Whole : Long_Long_Integer := Long_Long_Integer (Elapsed);
      Micros : Long_Long_Integer;
      Fraction : Duration;
      Fraction_Micros : Long_Long_Integer;
      Seconds : Long_Long_Integer;
      Usecs : Long_Long_Integer;
   begin
      if Duration (Whole) > Elapsed then
         Whole := Whole - 1;
      end if;

      Fraction := Elapsed - Duration (Whole);
      Fraction_Micros := Long_Long_Integer (Fraction * 1_000_000.0);

      if Duration (Fraction_Micros) / 1_000_000.0 > Fraction then
         Fraction_Micros := Fraction_Micros - 1;
      end if;

      Micros := Whole * 1_000_000 + Fraction_Micros;

      if Micros <= Last_Tid_Micros then
         Micros := Last_Tid_Micros + 1;
      end if;

      Last_Tid_Micros := Micros;
      Seconds := Micros / 1_000_000;
      Usecs := Micros mod 1_000_000;

      return Zero_Pad (Seconds, 10) & "." & Zero_Pad (Usecs, 6);
   end Tid;

   function MD5_Hex (Value : String) return String is
   begin
      return GNAT.MD5.Digest (Value);
   end MD5_Hex;

   function New_Clear_Password return String is
   begin
      return Random_Hex & Random_Hex & Random_Hex;
   end New_Clear_Password;

   function ISO_UTC_Now return String is
      Image : constant String :=
        Ada.Calendar.Formatting.Image
          (Date                  => Ada.Calendar.Clock,
           Include_Time_Fraction => False,
           Time_Zone             => 0);
   begin
      return Image (Image'First .. Image'First + 9)
        & "T"
        & Image (Image'First + 11 .. Image'Last)
        & "Z";
   end ISO_UTC_Now;

   --  The key pair is written to memory, never to disk: the secret half
   --  leaves here only in Secret.
   procedure Generate_RSA_Keypair
     (Secret : out Unbounded_String;
      Public : out Unbounded_String)
   is
      package SSL renames Stabbypossum_OpenSSL_Handles;
      Ctx        : SSL.PKey_Ctx;
      Key        : SSL.PKey;
      Secret_Bio : SSL.BIO;
      Public_Bio : SSL.BIO;
   begin
      Ctx.Handle := EVP_PKEY_CTX_New_Id (EVP_PKEY_RSA, System.Null_Address);

      if Ctx.Handle = System.Null_Address
        or else EVP_PKEY_Keygen_Init (Ctx.Handle) <= 0
        or else EVP_PKEY_CTX_Ctrl
          (Ctx.Handle,
           EVP_PKEY_RSA,
           EVP_PKEY_OP_KEYGEN,
           EVP_PKEY_CTRL_RSA_KEYGEN_BITS,
           2048,
           System.Null_Address) <= 0
        or else EVP_PKEY_Keygen (Ctx.Handle, Key.Handle'Access) <= 0
      then
         raise Constraint_Error with "cannot create RSA key";
      end if;

      Secret_Bio.Handle := SSL.New_Memory_BIO;
      Public_Bio.Handle := SSL.New_Memory_BIO;

      if Secret_Bio.Handle = System.Null_Address
        or else Public_Bio.Handle = System.Null_Address
        or else PEM_Write_Bio_Private_Key
          (Secret_Bio.Handle,
           Key.Handle,
           System.Null_Address,
           System.Null_Address,
           0,
           System.Null_Address,
           System.Null_Address) <= 0
        or else PEM_Write_Bio_Pubkey (Public_Bio.Handle, Key.Handle) <= 0
      then
         raise Constraint_Error with "cannot write RSA key";
      end if;

      Secret := To_Unbounded_String (SSL.Memory_Text (Secret_Bio));
      Public := To_Unbounded_String (SSL.Memory_Text (Public_Bio));
      if Length (Secret) = 0 or else Length (Public) = 0 then
         raise Constraint_Error with "cannot read RSA key";
      end if;
   end Generate_RSA_Keypair;

   function Instance_Key_Folder
     (Config : Stabbypossum_Server_Config.Server_Config) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
         Instance_Key_ID));

   function Instance_Public_Key
     (Config : Stabbypossum_Server_Config.Server_Config) return String
   is
      Path : constant String :=
        Ada.Directories.Compose (Instance_Key_Folder (Config), "public.pem");
   begin
      if not Stabbypossum_FS.Exists (Path) then
         return "";
      end if;
      return Stabbypossum_FS.Read_Text_File_Under
        (To_String (Config.Basedir), Path);
   exception
      when others =>
         return "";
   end Instance_Public_Key;

   function Ensure_Instance_Key
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
      Base   : constant String := To_String (Config.Basedir);
      Folder : constant String := Instance_Key_Folder (Config);
      Had_Wallet : constant Boolean :=
        Stabbypossum_Signing_Keystore.Wallet_Exists (Config, Instance_Key_ID);
      Secret, Public : Unbounded_String;
   begin
      if Had_Wallet and then Instance_Public_Key (Config) /= "" then
         return True;
      elsif not Stabbypossum_Keystore.Ensure_Master_Key (Config)
        or else not Stabbypossum_FS.Create_Path_Under (Base, Folder)
      then
         return False;
      end if;

      --  A half without the other is a new pair: the public half is
      --  written last, so a pair is whole once it is there.
      Generate_RSA_Keypair (Secret, Public);
      return Length (Secret) > 0 and then Length (Public) > 0
        and then
          (if Had_Wallet
           then Stabbypossum_Signing_Keystore.Replace_Wallet
                  (Config, Instance_Key_ID, To_String (Secret))
           else Stabbypossum_Signing_Keystore.Create_Wallet
                  (Config, Instance_Key_ID, To_String (Secret)))
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Base, Ada.Directories.Compose (Folder, "public.pem"),
           To_String (Public));
   exception
      when others =>
         return False;
   end Ensure_Instance_Key;

   function Hash_New_Password
     (UID      : String;
      Password : String) return String
   is
   begin
      return Stabbypossum_Password_Hash.Hash_New (UID, Password);
   end Hash_New_Password;

   function Read_File (Path : String) return String is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Read_Text_File_Under (Root, Path);
   end Read_File;

   function Read_Text_Lines
     (Path          : String;
      Trim_Lines    : Boolean := True;
      Skip_Empty    : Boolean := True;
      Skip_Deleted  : Boolean := False;
      Maximum_Bytes : Natural := 0) return Line_Vectors.Vector
   is
      Result : Line_Vectors.Vector;
      Root   : constant String := Ada.Directories.Containing_Directory (Path);
      function Read_Source return String is
         Value : Unbounded_String;
         Status : Stabbypossum_FS.Bounded_Read_Status;
      begin
         if Maximum_Bytes = 0 then
            return Read_File (Path);
         end if;
         Stabbypossum_FS.Read_Exact_File_Under
           (Root, Path, Positive (Maximum_Bytes), Value, Status);
         case Status is
            when Stabbypossum_FS.Read_Succeeded => return To_String (Value);
            when Stabbypossum_FS.Read_Not_Found => return "";
            when others => raise Constraint_Error with "bounded reference read failed";
         end case;
      end Read_Source;
   begin
      if not Stabbypossum_FS.Exists_Under (Root, Path) then
         return Result;
      end if;

      declare
         Text  : constant String := Read_Source;
         First : Natural := Text'First;
      begin
         while Text /= "" and then First <= Text'Last loop
            declare
               Stop : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Source  => Text,
                    Pattern => String'(1 => ASCII.LF),
                    From    => First);
               Last : constant Natural :=
                 (if Stop = 0 then Text'Last else Stop - 1);
            begin
               if Last >= First then
                  declare
                     Line : constant String :=
                       (if Trim_Lines
                        then Ada.Strings.Fixed.Trim
                          (Text (First .. Last), Ada.Strings.Both)
                        else Text (First .. Last));
                  begin
                     if (not Skip_Empty or else Line /= "")
                       and then
                         (not Skip_Deleted
                          or else Line = ""
                          or else Line (Line'First) /= '-')
                     then
                        Result.Append (To_Unbounded_String (Line));
                     end if;
                  end;
               elsif not Skip_Empty then
                  Result.Append (Null_Unbounded_String);
               end if;

               exit when Stop = 0;
               First := Stop + 1;
            end;
         end loop;
      end;

      return Result;
   exception
      when others =>
         if Maximum_Bytes /= 0 then
            raise;
         end if;
         return Result;
   end Read_Text_Lines;

   function JSON_File_Is_Object (Path : String) return Boolean is
      use Stabbypossum_JSON;
      Value : Stabbypossum_JSON.Value;
   begin
      if not Stabbypossum_FS.Exists (Path) then
         return False;
      end if;

      Value := Read (Read_File (Path));
      return Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value;
   exception
      when others =>
         return False;
   end JSON_File_Is_Object;

   function User_Config
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value
   is
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
   begin
      return Stabbypossum_JSON.Read (Read_File (Path));
   exception
      when others =>
         return Stabbypossum_JSON.Create_Null;
   end User_Config;

   function String_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : String := "") return String renames Stabbypossum_JSON.String_Field;

   function Strip_HTML (Value : String) return String is
   begin
      return Stabbypossum_Escaping_Helpers.Strip_HTML (Value);
   end Strip_HTML;

   function Object_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return Stabbypossum_JSON.Value renames Stabbypossum_JSON.Optional_Field;

   function Boolean_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : Boolean := False) return Boolean renames Stabbypossum_JSON.Boolean_Field;

   function Natural_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : Natural := 0) return Natural renames Stabbypossum_JSON.Natural_Field;

   function Float_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : Float := 0.0) return Float renames Stabbypossum_JSON.Coerced_Float_Field;

   function Lower (Value : String) return String is
      Result : String := Value;
   begin
      for Ch of Result loop
         Ch := Ada.Characters.Handling.To_Lower (Ch);
      end loop;

      return Result;
   end Lower;

   function JSON_Contains_String
     (Value  : Stabbypossum_JSON.Value;
      Needle : String) return Boolean
   is
      use Stabbypossum_JSON;
   begin
      if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
         return String'(Stabbypossum_JSON.Get (Value)) = Needle;
      elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Array_Value then
         declare
            Arr : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Arr) loop
               if JSON_Contains_String (Get (Arr, Index), Needle) then
                  return True;
               end if;
            end loop;
         end;
      end if;

      return False;
   end JSON_Contains_String;

   function JSON_Field_Contains
     (Object : Stabbypossum_JSON.Value;
      Name   : String;
      Needle : String) return Boolean
   is
      use Stabbypossum_JSON;
   begin
      if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value and then Stabbypossum_JSON.Has_Field
        (Object, Name)
      then
         return JSON_Contains_String (Stabbypossum_JSON.Get (Object, Name), Needle);
      end if;

      return False;
   end JSON_Field_Contains;

   function In_Reply_To (Object : Stabbypossum_JSON.Value) return String is
      use Stabbypossum_JSON;
   begin
      if Stabbypossum_JSON.Kind (Object) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_JSON.Has_Field (Object, "inReplyTo")
      then
         return "";
      end if;

      declare
         Value : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Object, "inReplyTo");
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
            return String'(Stabbypossum_JSON.Get (Value));
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value then
            return String_Field (Value, "id");
         end if;
      end;

      return "";
   end In_Reply_To;

   function Is_Public_To (Object : Stabbypossum_JSON.Value) return Boolean is
      Public_Address : constant String :=
        "https://www.w3.org/ns/activitystreams#Public";
   begin
      return JSON_Field_Contains (Object, "to", Public_Address);
   end Is_Public_To;

   function Is_Local_ID
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return Is_Local_Object_ID
        (ID, To_String (User.Actor), To_String (User.Actor_Alt));
   end Is_Local_ID;

   function Pad
     (Value : Long_Long_Integer;
      Width : Positive) return String
   is
   begin
      return Stabbypossum_Number_Format_Helpers.Pad (Value, Width);
   end Pad;

   function Queue_Id (Offset_Seconds : Natural := 0) return String is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (1970, 1, 1, 0.0, Time_Zone => 0);
      Target : constant Ada.Calendar.Time :=
        Ada.Calendar.Clock + Duration (Offset_Seconds);
      Elapsed : constant Duration := Target - Epoch;
      Whole   : Long_Long_Integer := Long_Long_Integer (Elapsed);
   begin
      if Duration (Whole) > Elapsed then
         Whole := Whole - 1;
      end if;

      declare
         Fraction : constant Duration := Elapsed - Duration (Whole);
         Micros   : Natural := Natural (Fraction * 1_000_000.0);
      begin
         if Micros >= 1_000_000 then
            Whole := Whole + 1;
            Micros := 0;
         end if;

         return Pad (Whole, 10) & "." & Pad (Long_Long_Integer (Micros), 6);
      end;
   end Queue_Id;

   function Queue_Id_For_Retry
     (Retries       : Natural;
      Retry_Minutes : Natural := 0) return String
   is
   begin
      return Queue_Id
        (Stabbypossum_Queue_Worker_Helpers.Retry_Delay_Seconds
           (Retries, Retry_Minutes));
   end Queue_Id_For_Retry;

   function JSON_String (Value : String) return String is
      Result : String (1 .. Value'Length * 2 + 2);
      Last   : Natural := 1;
   begin
      Result (Last) := '"';

      for Ch of Value loop
         Last := Last + 1;

         if Ch = '"' or else Ch = '\' then
            Result (Last) := '\';
            Last := Last + 1;
         elsif Ch = ASCII.LF then
            Result (Last) := '\';
            Last := Last + 1;
            Result (Last) := 'n';
            goto Continue;
         end if;

         Result (Last) := Ch;
         <<Continue>>
      end loop;

      Last := Last + 1;
      Result (Last) := '"';

      return Result (1 .. Last);
   end JSON_String;


   function Open_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Result : out User) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
      UDir : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Base, "user"), UID);
      User_JSON : constant String :=
        Ada.Directories.Compose (UDir, "user.json");
      Key_JSON  : constant String :=
        Ada.Directories.Compose (UDir, "key.json");
      Actor     : constant String := To_String (Config.Baseurl) & "/" & UID;
      Actor_Alt : constant String :=
        To_String (Config.Baseurl) & "/users/" & UID;
      User_Config : Stabbypossum_JSON.Value;
      Key_Config  : Stabbypossum_JSON.Value;
   begin
      Result :=
        (UID       => Null_Unbounded_String,
         Name      => Null_Unbounded_String,
         Avatar    => Null_Unbounded_String,
         Header    => Null_Unbounded_String,
         Bio       => Null_Unbounded_String,
         Alias     => Null_Unbounded_String,
         Latitude  => Null_Unbounded_String,
         Longitude => Null_Unbounded_String,
         Metadata  => Null_Unbounded_String,
         Post_Langs => Null_Unbounded_String,
         Published => Null_Unbounded_String,
         Bot       => False,
         Approve_Followers => False,
         Show_Contact_Metrics => False,
         Indexable => False,
         Basedir   => Null_Unbounded_String,
         Actor     => Null_Unbounded_String,
         Actor_Alt => Null_Unbounded_String,
         Public_Key_Pem => Null_Unbounded_String,
         Passwd_Hash => Null_Unbounded_String,
         Moved_To  => Null_Unbounded_String,
         Moved_At  => 0);

      if not Validate_UID (UID)
        or else not Stabbypossum_FS.Exists (UDir)
        or else not JSON_File_Is_Object (User_JSON)
      then
         return False;
      end if;

      User_Config := Stabbypossum_JSON.Read (Read_File (User_JSON));

      declare
         -- The public key lives in user.json once a user is migrated to
         -- the encrypted signing keystore (see Stabbypossum_Signing_Keystore);
         -- key.json is only consulted here as a fallback for accounts not
         -- migrated yet.
         Public_Key_Field : constant String :=
           String_Field (User_Config, "public_key");
         Public_Key_Value : Unbounded_String;
      begin
         if Public_Key_Field /= "" then
            Public_Key_Value := To_Unbounded_String (Public_Key_Field);
         elsif JSON_File_Is_Object (Key_JSON) then
            Key_Config := Stabbypossum_JSON.Read (Read_File (Key_JSON));
            Public_Key_Value :=
              To_Unbounded_String (String_Field (Key_Config, "public"));
         else
            return False;
         end if;

         Result :=
           (UID       => To_Unbounded_String (UID),
            Name      => To_Unbounded_String
              (String_Field (User_Config, "name", UID)),
            Avatar    => To_Unbounded_String
              (String_Field (User_Config, "avatar")),
            Header    => To_Unbounded_String
              (String_Field (User_Config, "header")),
            Bio       => To_Unbounded_String
              (String_Field (User_Config, "bio")),
            Alias     => To_Unbounded_String
              (String_Field (User_Config, "alias")),
            Latitude  => To_Unbounded_String
              (String_Field (User_Config, "latitude")),
            Longitude => To_Unbounded_String
              (String_Field (User_Config, "longitude")),
            Metadata  => To_Unbounded_String
              (String_Field (User_Config, "metadata")),
            Post_Langs => To_Unbounded_String
              (String_Field (User_Config, "post_langs")),
            Published => To_Unbounded_String
              (String_Field (User_Config, "published")),
            Bot       => Boolean_Field (User_Config, "bot"),
            Approve_Followers =>
              Boolean_Field (User_Config, "approve_followers"),
            Show_Contact_Metrics =>
              Boolean_Field (User_Config, "show_contact_metrics"),
            Indexable => Boolean_Field (User_Config, "indexable"),
            Basedir   => To_Unbounded_String (UDir),
            Actor     => To_Unbounded_String (Actor),
            Actor_Alt => To_Unbounded_String (Actor_Alt),
            Public_Key_Pem => Public_Key_Value,
            Passwd_Hash => To_Unbounded_String
              (String_Field (User_Config, "passwd")),
            Moved_To  => To_Unbounded_String
              (String_Field (User_Config, "moved_to")),
            Moved_At  =>
              (if Stabbypossum_JSON.Kind
                    (Stabbypossum_JSON.Field (User_Config, "moved_at"))
                  = Stabbypossum_JSON.Integer_Value
               then Stabbypossum_JSON.Get
                      (Stabbypossum_JSON.Field (User_Config, "moved_at"))
               else 0));
      end;

      return True;
   end Open_User;

   procedure Remove_Left_Key_Files
     (Config : Stabbypossum_Server_Config.Server_Config)
   is
      Base      : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Basedir);
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Search    : Stabbypossum_FS.Search_Type;
      Ent       : Ada.Directories.Directory_Entry_Type;

      procedure Remove (Folder, Name : String) is
         Path : constant String := Ada.Directories.Compose (Folder, Name);
      begin
         if not Stabbypossum_FS.Exists_Under (Base, Path) then
            return;
         elsif Stabbypossum_FS.Delete_File_Under (Base, Path) then
            Stabbypossum_Log.Info_XULF
              (Context => "storage.keys",
               Event   => "left-key-file-removed",
               Reason  => "written-by-an-older-release",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 1,
               Site    => "xulf-5cde8bc8-c9c9-4be7-9684-badc83a51db7",
               Extra   => Stabbypossum_Log.Field ("path", Path));
         else
            Stabbypossum_Log.Error_XULF
              (Context => "storage.keys",
               Event   => "left-key-file-not-removed",
               Reason  => "delete-failed",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 1,
               Site    => "xulf-a27e9c46-1992-4f27-ac01-c5f183ebf65e",
               Extra   =>
                 Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("retry", "next-start"));
         end if;
      end Remove;
   begin
      if not Stabbypossum_FS.Exists (User_Root) then
         return;
      end if;
      Stabbypossum_FS.Start_Search
        (Search, User_Root, "*",
         [Ada.Directories.Directory => True, others => False]);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Ent);
         declare
            Name   : constant String := Ada.Directories.Simple_Name (Ent);
            Folder : constant String :=
              Ada.Directories.Compose (User_Root, Name);
         begin
            if Name /= "." and then Name /= ".." then
               Remove (Folder, "key.secret.tmp");
               Remove (Folder, "key.public.tmp");
            end if;
         end;
      end loop;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "storage.keys",
            Event   => "left-key-files-not-checked",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Site    => "xulf-4ebc270e-de4b-433a-9bdf-679159b505ae",
            Extra   => Stabbypossum_Log.Field ("retry", "next-start"));
   end Remove_Left_Key_Files;

   procedure For_Each_Local_User
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Process : not null access procedure (UID : String))
   is
      User_Root : constant String :=
        Ada.Directories.Compose
          (Ada.Strings.Unbounded.To_String (Config.Basedir), "user");
      Search  : Stabbypossum_FS.Search_Type;
      Ent     : Ada.Directories.Directory_Entry_Type;
      Started : Boolean := False;
   begin
      if not Stabbypossum_FS.Exists (User_Root) then
         return;
      end if;

      Stabbypossum_FS.Start_Search
        (Search, User_Root, "*",
         [Ada.Directories.Directory => True, others => False]);
      Started := True;

      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Ent);
         declare
            UID   : constant String := Ada.Directories.Simple_Name (Ent);
            Owner : User;
         begin
            if UID /= "."
              and then UID /= ".."
              and then Open_User (Config, UID, Owner)
            then
               Process (UID);
            end if;
         end;
      end loop;

      Stabbypossum_FS.End_Search (Search);
   exception
      when others =>
         if Started then
            Stabbypossum_FS.End_Search (Search);
         end if;
   end For_Each_Local_User;

   function Local_User_Count
     (Config : Stabbypossum_Server_Config.Server_Config) return Natural
   is
      Total : Natural := 0;

      procedure Count (UID : String) is
         pragma Unreferenced (UID);
      begin
         if Total < Natural'Last then
            Total := Total + 1;
         end if;
      end Count;
   begin
      For_Each_Local_User (Config, Count'Access);
      return Total;
   exception
      when others =>
         --  A count we could not finish is not a small count.  Zero
         --  switches the tarpit's score off, which is the safe
         --  direction: nothing is delayed because of a failed listing.
         return 0;
   end Local_User_Count;

   function Set_User_Alias
     (User      : Stabbypossum_Storage.User;
      Alias     : String;
      Alias_Raw : String) return Boolean
   is
      use Stabbypossum_JSON;
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
      Config_JSON : Stabbypossum_JSON.Value := User_Config (User);
   begin
      if Stabbypossum_JSON.Kind (Config_JSON) /= Stabbypossum_JSON.Object_Value then
         return False;
      end if;

      Stabbypossum_JSON.Set_Field (Config_JSON, "alias", Alias);
      Stabbypossum_JSON.Set_Field (Config_JSON, "alias_raw", Alias_Raw);
      return Write_JSON_File (Path, Config_JSON, True);
   end Set_User_Alias;

   function Set_User_Moved
     (User   : Stabbypossum_Storage.User;
      Target : String;
      Since  : Long_Long_Integer) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
      Config_JSON : Stabbypossum_JSON.Value := User_Config (User);
   begin
      if Stabbypossum_JSON.Kind (Config_JSON) /= Stabbypossum_JSON.Object_Value then
         return False;
      end if;
      Stabbypossum_JSON.Set_Field (Config_JSON, "moved_to", Target);
      Stabbypossum_JSON.Set_Field
        (Config_JSON, "moved_at",
         Stabbypossum_JSON.Create (Interfaces.Integer_64 (Since)));
      return Write_JSON_File (Path, Config_JSON, True);
   end Set_User_Moved;

   function Moved_Allows
     (User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
      Kind : constant String := String_Field (Message, "type");
      Object : constant Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Field (Message, "object");
      Object_ID : constant String :=
        (if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.String_Value
         then Stabbypossum_JSON.Get (Object)
         else String_Field (Object, "id"));
   begin
      return Length (User.Moved_To) = 0
        or else Kind in "Move" | "Undo" | "Delete" | "Reject"
        or else (Kind = "Update" and then Object_ID = To_String (User.Actor));
   exception
      when others =>
         return False;
   end Moved_Allows;

   --  Logged once per drop: a moved account is read-only, and what it
   --  would have sent is not lost silently.
   procedure Note_Moved_Drop
     (User : Stabbypossum_Storage.User; Message : Stabbypossum_JSON.Value) is
   begin
      Stabbypossum_Log.Info_XULF
        (Context => "storage.queue",
         Event   => "output-dropped",
         Reason  => "account-moved",
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("moved-to", To_String (User.Moved_To))
           & Stabbypossum_Log.Field ("type", String_Field (Message, "type"))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "uid,moved-to,type,retry");
   end Note_Moved_Drop;

   function Create_User_Files
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String) return Boolean;

   --  A name in the grave is never handed out again, and a creation that
   --  fails half way leaves nothing behind: a folder without an account
   --  is what every task walking user/ then trips over.
   function Create_User_Internal
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
      UDir : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Base, "user"), UID);
   begin
      if Password = ""
        or else not Validate_UID (UID)
        or else UID = Federated_UID
        or else Stabbypossum_FS.Exists (UDir)
        or else Stabbypossum_FS.Exists
          (Ada.Directories.Compose
             (Ada.Directories.Compose (Base, "grave"), MD5_Hex (UID)))
      then
         return False;
      end if;

      if Create_User_Files (Config, UID, Password) then
         return True;
      end if;

      Stabbypossum_Log.Error_XULF
        (Context => "storage.user",
         Event   => "create-failed",
         Reason  => "rolled-back",
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 1,
         Site    => "xulf-1d7c4e92-5a38-4b06-8f2e-9b3a6c0d7e41",
         Extra   =>
           Stabbypossum_Log.Field ("uid", UID)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "uid,retry");
      begin
         if Stabbypossum_Signing_Keystore.Wallet_Exists (Config, UID)
           and then not Stabbypossum_Keystore_IO.Delete (Base, UID)
         then
            null;
         end if;
         if Stabbypossum_FS.Exists (UDir) then
            Stabbypossum_FS.Delete_Tree (UDir);
         end if;
      exception
         when others =>
            Stabbypossum_Log.Error_XULF
              (Context => "storage.user",
               Event   => "rollback-failed",
               Reason  => "partial-user-left",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 1,
               Site    => "xulf-6a0e3f18-c947-4d2b-b5a1-0f8d2c7e4b93",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,retry");
      end;
      return False;
   exception
      when others =>
         return False;
   end Create_User_Internal;

   function Create_User_Files
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
      UDir : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Base, "user"), UID);
      User_JSON : constant String :=
        Ada.Directories.Compose (UDir, "user.json");
   begin

      -- Self-sufficient regardless of whether `stabbypossum init`/`upgrade`
      -- already bootstrapped the master key on this basedir: a new
      -- user's signing wallet must never end up locked with a
      -- blank-derived password.
      if not Stabbypossum_Keystore.Ensure_Master_Key (Config) then
         return False;
      end if;

      if not Stabbypossum_FS.Create_Path_Under (Base, UDir)
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "followers"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "following"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "muted"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "auto-muted"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "account-health"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "hidden"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "public"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "private"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "pinned"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "queue"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "history"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "import"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "export"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "sched"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (UDir, "static"))
      then
         return False;
      end if;

      declare
         Secret, Public : Unbounded_String;
      begin
         Generate_RSA_Keypair (Secret, Public);

         if not Stabbypossum_Signing_Keystore.Create_Wallet
           (Config, UID, To_String (Secret))
         then
            return False;
         end if;

         declare
            User_Payload : constant String :=
              "{"
              & """uid"":" & JSON_String (UID) & ","
              & """name"":" & JSON_String (UID) & ","
              & """avatar"":"""","
              & """bio"":"""","
              & """cw"":"""","
              & """disable_follow_maturity_gate"":false,"
              & """published"":" & JSON_String (ISO_UTC_Now) & ","
              & """public_key"":" & JSON_String (To_String (Public)) & ","
              & """passwd"":"
              & JSON_String (Hash_New_Password (UID, Password))
              & "}";
         begin
            if not Stabbypossum_FS.Write_Text_File_Under
              (Base, User_JSON, User_Payload)
            then
               return False;
            end if;
         end;
      end;

      Stabbypossum_Log.Info_XULF
        (Context => "storage.user",
         Event   => "created",
         Reason  => "user-created",
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 1535,
         Extra   => Stabbypossum_Log.Field ("uid", UID));
      return True;
   exception
      when others =>
         return False;
   end Create_User_Files;

   function Create_User
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : out Text) return Boolean
   is
      Clear : constant String := New_Clear_Password;
      OK    : constant Boolean :=
        Create_User_Internal (Config, UID, Clear);
   begin
      Password :=
        (if OK then To_Unbounded_String (Clear) else Null_Unbounded_String);
      return OK;
   end Create_User;

   function Create_User_With_Password
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String) return Boolean
   is
   begin
      return Create_User_Internal (Config, UID, Password);
   end Create_User_With_Password;

   function Initialize_Server
     (Basedir     : String;
      Address     : String;
      Port        : Natural;
      Host        : String;
      Prefix      : String;
      Admin_Email : String) return Boolean
   is
      Clean_Basedir : constant String :=
        (if Basedir'Length > 1 and then Basedir (Basedir'Last) = '/'
         then Basedir (Basedir'First .. Basedir'Last - 1)
         else Basedir);
      Clean_Prefix : constant String :=
        (if Prefix'Length > 1 and then Prefix (Prefix'Last) = '/'
         then Prefix (Prefix'First .. Prefix'Last - 1)
         else Prefix);
      Port_Text : constant String :=
        Ada.Strings.Fixed.Trim (Natural'Image (Port), Ada.Strings.Left);
      Server_JSON : constant String :=
        "{"
        & """host"":" & JSON_String (Host) & ","
        & """prefix"":" & JSON_String (Clean_Prefix) & ","
        & """address"":" & JSON_String (Address) & ","
        & """port"":" & Port_Text & ","
        & """layout"":2.7,"
        & """dbglevel"":0,"
        & """debug"":false,"
        & """queue_retry_minutes"":2,"
        & """queue_retry_max"":16,"
        & """queue_timeout"":6,"
        & """queue_timeout_2"":8,"
        & """cssurls"":[""""],"
        & """def_timeline_entries"":50,"
        & """max_timeline_entries"":50,"
        & """max_public_entries"":20,"
        & """timeline_purge_days"":120,"
        & """local_purge_days"":0,"
        & """min_account_age"":0,"
        & """admin_email"":" & JSON_String (Admin_Email) & ","
        & """admin_account"":"""","
        & """title"":"""","
        & """short_description"":"""","
        & """about"":""" & Stabbypossum_Greeting_Helpers.Default_About & ""","
        & """favicon_url"":"""","
        & """short_description_raw"":false,"
        & """protocol"":""https"","
        & """fastcgi"":false,"
        & """disable_history"":true,"
        & """keep_replied_posts"":false,"
        & """keep_replied_me"":false,"
        & """propagate_local_purge"":false,"
        & """purge_static"":false,"
        & """shared_inboxes"":false,"
        & """disable_emojireact"":false,"
        & """disable_block_notifications"":false,"
        & """disable_notify_webhook"":false,"
        & """disable_email_notifications"":false,"
        & """smtp_url"":"""","
        & """smtp_username"":"""","
        & """smtp_password"":"""","
        & """vkey"":"""","
        & """http_headers"":{}"
        & "}";
      Greeting : constant String :=
        "%instance_default_greeting%";
      CSS : constant String :=
        "body { max-width: 48em; margin: auto; line-height: 1.5; "
        & "padding: 0.8em; word-wrap: break-word; }" & ASCII.LF
        & "pre { overflow-x: scroll; }" & ASCII.LF
        & "blockquote { font-style: italic; }" & ASCII.LF
        & ".snac-embedded-video, img { max-width: 100% }" & ASCII.LF
        & ".snac-avatar { float: left; height: 2.5em; width: 2.5em; "
        & "padding: 0.25em }" & ASCII.LF
        & ".snac-post { border-top: 1px solid #a0a0a0; padding-top: 0.5em; "
        & "padding-bottom: 0.5em; }" & ASCII.LF
        & "@media (prefers-color-scheme: dark) { body, input, textarea "
        & "{ background-color: #000; color: #fff; } a { color: #7799dd } }";
   begin
      if Clean_Basedir = "" or else Host = "" then
         return False;
      end if;

      if Stabbypossum_FS.Exists (Clean_Basedir) then
         return False;
      end if;

      if not Stabbypossum_FS.Create_Path_Under (Clean_Basedir, Clean_Basedir)
        or else not Stabbypossum_FS.Create_Path_Under
          (Clean_Basedir, Ada.Directories.Compose (Clean_Basedir, "user"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Clean_Basedir, Ada.Directories.Compose (Clean_Basedir, "object"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Clean_Basedir, Ada.Directories.Compose (Clean_Basedir, "queue"))
        or else not Stabbypossum_FS.Create_Path_Under
          (Clean_Basedir, Ada.Directories.Compose (Clean_Basedir, "lang"))
      then
         return False;
      end if;

      if not Write_Text_File
        (Ada.Directories.Compose (Clean_Basedir, "greeting.html"),
         Greeting)
      then
         return False;
      end if;

      if not Write_Text_File
        (Ada.Directories.Compose (Clean_Basedir, "style.css"), CSS)
      then
         return False;
      end if;

      if not Write_Text_File
        (Ada.Directories.Compose (Clean_Basedir, "server.json"),
         Stabbypossum_JSON.Write
           (Stabbypossum_JSON.Read (Server_JSON)))
      then
         return False;
      end if;

      return Stabbypossum_Keystore.Ensure_Master_Key
        (Stabbypossum_Server_Config.Load (Clean_Basedir));
   exception
      when others =>
         return False;
   end Initialize_Server;

   -- Idempotent, not a layout migration: moves an existing user's
   -- plaintext private key into the encrypted signing keystore the
   -- first time this account is seen with keystore-aware code. The
   -- public key (not secret) moves into user.json so routine profile
   -- loads never need to open the wallet. key.json is only renamed to
   -- key.json.migrated after the new wallet has been reopened and its
   -- content verified byte-for-byte; any failure along the way leaves
   -- key.json untouched so the account keeps working off the old file
   -- until the next pass retries.
   procedure Migrate_One_User_Signing_Key
     (Clean_Basedir : String;
      User_Root     : String;
      UID           : String)
   is
      use Stabbypossum_JSON;
      Config : constant Stabbypossum_Server_Config.Server_Config :=
        Stabbypossum_Server_Config.Load (Clean_Basedir);
      UDir : constant String := Ada.Directories.Compose (User_Root, UID);
      Key_JSON_Path : constant String :=
        Ada.Directories.Compose (UDir, "key.json");
      User_JSON_Path : constant String :=
        Ada.Directories.Compose (UDir, "user.json");
   begin
      if Stabbypossum_Signing_Keystore.Wallet_Exists (Config, UID)
        or else not JSON_File_Is_Object (Key_JSON_Path)
      then
         return;
      end if;

      declare
         Key_Config : constant Stabbypossum_JSON.Value :=
           Read (Read_File (Key_JSON_Path));
         Secret : constant String := String_Field (Key_Config, "secret");
         Public : constant String := String_Field (Key_Config, "public");
      begin
         if Secret = ""
           or else not Stabbypossum_Signing_Keystore.Create_Wallet
             (Config, UID, Secret)
           or else not Stabbypossum_Signing_Keystore.Verify_Wallet
             (Config, UID, Secret)
         then
            return;
         end if;

         if Public /= "" and then JSON_File_Is_Object (User_JSON_Path) then
            declare
               User_Config : Stabbypossum_JSON.Value :=
                 Read (Read_File (User_JSON_Path));
            begin
               Stabbypossum_JSON.Set_Field (User_Config, "public_key", Public);
               if not Write_JSON_File (User_JSON_Path, User_Config, True) then
                  return;
               end if;
            end;
         end if;

         Stabbypossum_FS.Rename
           (Key_JSON_Path, Key_JSON_Path & ".migrated");
      exception
         when others =>
            null;
      end;
   end Migrate_One_User_Signing_Key;

   function Bootstrap_Signing_Keystore
     (Basedir : String;
      Error   : out Text) return Boolean
   is
      Clean_Basedir : constant String :=
        (if Basedir'Length > 1 and then Basedir (Basedir'Last) = '/'
         then Basedir (Basedir'First .. Basedir'Last - 1)
         else Basedir);
      User_Root : constant String :=
        Ada.Directories.Compose (Clean_Basedir, "user");
      Search  : Stabbypossum_FS.Search_Type;
      Ent     : Ada.Directories.Directory_Entry_Type;
      Started : Boolean := False;
   begin
      Error := Null_Unbounded_String;

      if not Stabbypossum_Keystore.Ensure_Master_Key
        (Stabbypossum_Server_Config.Load (Clean_Basedir))
      then
         Error := To_Unbounded_String
           ("ERROR: cannot create keystore master key");
         return False;
      end if;

      if not Stabbypossum_FS.Exists (User_Root) then
         return True;
      end if;

      Stabbypossum_FS.Start_Search
        (Search, User_Root, "*",
         [Ada.Directories.Directory => True, others => False]);
      Started := True;

      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Ent);
         declare
            UID : constant String := Ada.Directories.Simple_Name (Ent);
         begin
            if UID /= "." and then UID /= ".." then
               Migrate_One_User_Signing_Key (Clean_Basedir, User_Root, UID);
            end if;
         end;
      end loop;

      Stabbypossum_FS.End_Search (Search);
      return True;
   exception
      when others =>
         if Started then
            Stabbypossum_FS.End_Search (Search);
         end if;
         Error := To_Unbounded_String ("ERROR: keystore bootstrap failed");
         return False;
   end Bootstrap_Signing_Keystore;

   function Upgrade_Server
     (Basedir : String;
      Error   : out Text) return Boolean
   is
      use Stabbypossum_JSON;

      Disk_Layout : constant Float := 2.7;
      Clean_Basedir : constant String :=
        (if Basedir'Length > 1 and then Basedir (Basedir'Last) = '/'
         then Basedir (Basedir'First .. Basedir'Last - 1)
         else Basedir);
      Config_Path : constant String :=
        Ada.Directories.Compose (Clean_Basedir, "server.json");
      Config_JSON : Stabbypossum_JSON.Value := Read (Read_File (Config_Path));
      Layout      : Float := Float_Field (Config_JSON, "layout", 0.0);
      Changed     : Natural := 0;

      function User_Root return String is
      begin
         return Ada.Directories.Compose (Clean_Basedir, "user");
      end User_Root;

      procedure Log_Upgrade_Item_Retained
        (UID    : String;
         Source : String;
         Reason : String;
         Retry  : Boolean := False)
      is
      begin
         Stabbypossum_Log.Warn_XULF
           (Context => "storage.upgrade",
            Event   => "item-retained",
            Reason  => Reason,
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1276,
            Site    => "xulf-34ec869a-1679-4c62-858d-ab6286ccf64b",
            Extra   =>
              Stabbypossum_Log.Field ("action", "retain-legacy-item")
              & Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("source", Source)
              & Stabbypossum_Log.Field
                  ("retry", (if Retry then "true" else "false")),
            Required_Fields => "action,uid,source,retry");
      end Log_Upgrade_Item_Retained;

      procedure For_Each_User
        (Process : not null access procedure (UID : String))
      is
         Search  : Stabbypossum_FS.Search_Type;
         Ent     : Ada.Directories.Directory_Entry_Type;
         Started : Boolean := False;
      begin
         if not Stabbypossum_FS.Exists (User_Root) then
            return;
         end if;

         Stabbypossum_FS.Start_Search
           (Search, User_Root, "*",
            [Ada.Directories.Directory => True, others => False]);
         Started := True;

         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Ent);
            declare
               UID : constant String := Ada.Directories.Simple_Name (Ent);
            begin
               if UID /= "." and then UID /= ".." then
                  Process (UID);
               end if;
            end;
         end loop;

         Stabbypossum_FS.End_Search (Search);
      exception
         when others =>
            if Started then
               Stabbypossum_FS.End_Search (Search);
            end if;
      end For_Each_User;

      procedure Rename_User_Actors (UID : String) is
         Actors_Dir : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (User_Root, UID), "actors");
         Search  : Stabbypossum_FS.Search_Type;
         Ent     : Ada.Directories.Directory_Entry_Type;
         Started : Boolean := False;
      begin
         if not Stabbypossum_FS.Exists (Actors_Dir) then
            return;
         end if;

         Stabbypossum_FS.Start_Search
           (Search, Actors_Dir, "*.json",
            [Ada.Directories.Ordinary_File => True, others => False]);
         Started := True;

         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Ent);
            declare
               Old_Path : constant String := Ada.Directories.Full_Name (Ent);
               Name     : constant String := Ada.Directories.Simple_Name (Ent);
               Obj_Dir  : constant String :=
                 Ada.Directories.Compose
                   (Ada.Directories.Compose (Clean_Basedir, "object"),
                    Name (Name'First .. Name'First + 1));
            begin
               Stabbypossum_FS.Create_Path (Obj_Dir);
               Stabbypossum_FS.Rename
                 (Old_Path, Ada.Directories.Compose (Obj_Dir, Name));
            exception
               when others =>
                  null;
            end;
         end loop;

         Stabbypossum_FS.End_Search (Search);
         Stabbypossum_FS.Delete_Directory (Actors_Dir);
      exception
         when others =>
            if Started then
               Stabbypossum_FS.End_Search (Search);
            end if;
      end Rename_User_Actors;

      procedure Rename_User_Muted (UID : String) is
         Muted_Dir : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (User_Root, UID), "muted");
         Hidden_Dir : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (User_Root, UID), "hidden");
         Search  : Stabbypossum_FS.Search_Type;
         Ent     : Ada.Directories.Directory_Entry_Type;
         Started : Boolean := False;
      begin
         Stabbypossum_FS.Create_Path (Hidden_Dir);

         if not Stabbypossum_FS.Exists (Muted_Dir) then
            return;
         end if;

         Stabbypossum_FS.Start_Search
           (Search, Muted_Dir, "*.json",
            [Ada.Directories.Ordinary_File => True, others => False]);
         Started := True;

         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Ent);
            declare
               Old_Path : constant String := Ada.Directories.Full_Name (Ent);
            begin
               Stabbypossum_FS.Rename
                 (Old_Path, Old_Path (Old_Path'First .. Old_Path'Last - 5));
            exception
               when others =>
                  null;
            end;
         end loop;

         Stabbypossum_FS.End_Search (Search);
      exception
         when others =>
            if Started then
               Stabbypossum_FS.End_Search (Search);
            end if;
      end Rename_User_Muted;

      procedure Create_Public_Private (UID : String) is
         UDir : constant String := Ada.Directories.Compose (User_Root, UID);
      begin
         Stabbypossum_FS.Create_Path (Ada.Directories.Compose (UDir, "public"));
         Stabbypossum_FS.Create_Path (Ada.Directories.Compose (UDir, "private"));
      end Create_Public_Private;

      procedure Upgrade_Followers (UID : String) is
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Clean_Basedir);
         User : Stabbypossum_Storage.User;
         Followers_Dir : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (User_Root, UID), "followers");
         Search  : Stabbypossum_FS.Search_Type;
         Ent     : Ada.Directories.Directory_Entry_Type;
         Started : Boolean := False;
      begin
         if not Open_User (Config, UID, User) then
            return;
         end if;

         case Stabbypossum_FS.Probe_Path_Under
           (User_Root, Followers_Dir)
         is
            when Stabbypossum_FS.Probe_Missing =>
               return;
            when Stabbypossum_FS.Probe_Indeterminate =>
               Log_Upgrade_Item_Retained
                 (UID,
                  Followers_Dir,
                  "legacy-followers-directory-probe-indeterminate",
                  Retry => True);
               return;
            when Stabbypossum_FS.Probe_Present =>
               null;
         end case;

         Stabbypossum_FS.Start_Search
           (Search, Followers_Dir, "*.json",
            [Ada.Directories.Ordinary_File => True, others => False]);
         Started := True;

         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Ent);
            declare
               Path : constant String := Ada.Directories.Full_Name (Ent);
               Obj  : constant Stabbypossum_JSON.Value := Read (Read_File (Path));
               Actor : constant String := String_Field (Obj, "actor");
               Migrated : Boolean := False;
               Durable : Boolean := False;
            begin
               if String_Field (Obj, "type") = "Follow" and then Actor /= "" then
                  Migrated := Add_Follower (Config, User, Actor);
                  Durable := Migrated
                    and then Stabbypossum_FS.Sync_Storage_File_Under
                      (Clean_Basedir, Cache_Path (User, "followers", Actor))
                    and then Stabbypossum_FS.Sync_Storage_File_Under
                      (Clean_Basedir, Ada.Directories.Compose
                         (To_String (User.Basedir), "followers.idx"));

                  if Stabbypossum_FS_Helpers.Migration_Source_Can_Retire
                    (Destination_Durable => Durable)
                  then
                     pragma Assert
                       (Stabbypossum_FS_Helpers.Migration_Source_Can_Retire
                          (Destination_Durable => Durable));
                     Stabbypossum_FS.Delete_File (Path);
                  else
                     Log_Upgrade_Item_Retained
                       (UID, Path, (if Migrated
                                    then "legacy-follower-sync-failed"
                                    else "legacy-follower-write-failed"));
                  end if;
               else
                  Log_Upgrade_Item_Retained
                    (UID, Path, "legacy-follower-invalid");
               end if;
            exception
               when others =>
                  Log_Upgrade_Item_Retained
                    (UID, Path, "legacy-follower-exception");
            end;
         end loop;

         Stabbypossum_FS.End_Search (Search);
      exception
         when others =>
            if Started then
               Stabbypossum_FS.End_Search (Search);
            end if;
      end Upgrade_Followers;

      procedure Upgrade_Old_Timeline
        (UID       : String;
         Old_Cache : String)
      is
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Clean_Basedir);
         User : Stabbypossum_Storage.User;
         Old_Dir : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (User_Root, UID), Old_Cache);
         Search  : Stabbypossum_FS.Search_Type;
         Ent     : Ada.Directories.Directory_Entry_Type;
         Started : Boolean := False;
      begin
         if not Open_User (Config, UID, User) then
            return;
         end if;

         case Stabbypossum_FS.Probe_Path_Under (User_Root, Old_Dir) is
            when Stabbypossum_FS.Probe_Missing =>
               return;
            when Stabbypossum_FS.Probe_Indeterminate =>
               Log_Upgrade_Item_Retained
                 (UID,
                  Old_Dir,
                  "legacy-timeline-directory-probe-indeterminate",
                  Retry => True);
               return;
            when Stabbypossum_FS.Probe_Present =>
               null;
         end case;

         Stabbypossum_FS.Start_Search
           (Search, Old_Dir, "*.json",
            [Ada.Directories.Ordinary_File => True, others => False]);
         Started := True;

         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Ent);
            declare
               Path : constant String := Ada.Directories.Full_Name (Ent);
               Obj  : Stabbypossum_JSON.Value := Read (Read_File (Path));
               Meta : constant Stabbypossum_JSON.Value := Object_Field (Obj, "_snac");
               ID   : constant String := String_Field (Obj, "id");
               Materialized : Boolean := False;
               Metadata_OK  : Boolean := True;
               Durable      : Boolean := False;
               Has_Announce : Boolean := False;
               Has_Like     : Boolean := False;

               function Sync_Optional (Target : String) return Boolean is
               begin
                  case Stabbypossum_FS.Probe_Path_Under (Clean_Basedir, Target) is
                     when Stabbypossum_FS.Probe_Missing => return True;
                     when Stabbypossum_FS.Probe_Indeterminate => return False;
                     when Stabbypossum_FS.Probe_Present =>
                        return Stabbypossum_FS.Sync_Storage_File_Under
                          (Clean_Basedir, Target);
                  end case;
               end Sync_Optional;
            begin
               if Stabbypossum_JSON.Kind (Obj) = Stabbypossum_JSON.Object_Value and then ID /= "" then
                  Stabbypossum_JSON.Unset_Field (Obj, "_snac");

                  if Old_Cache = "timeline" then
                     Materialized :=
                       Add_Timeline_Object (Config, User, ID, Obj);
                  elsif ID'Length >= To_String (User.Actor)'Length
                    and then ID
                      (ID'First
                       .. ID'First + To_String (User.Actor)'Length - 1)
                      = To_String (User.Actor)
                  then
                     Materialized :=
                       Add_Timeline_Object (Config, User, ID, Obj);
                  else
                     Materialized := Overwrite_Object (Config, ID, Obj);
                  end if;

                  if Materialized and then Stabbypossum_JSON.Kind (Meta) = Stabbypossum_JSON.Object_Value then
                     declare
                        Announced : constant Stabbypossum_JSON.Value :=
                          Object_Field (Meta, "announced_by");
                        Liked : constant Stabbypossum_JSON.Value :=
                          Object_Field (Meta, "liked_by");
                     begin
                        if Stabbypossum_JSON.Kind (Announced) = Stabbypossum_JSON.Array_Value then
                           declare
                              Items : constant Stabbypossum_JSON.Value :=
                                Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Announced));
                           begin
                              for I in 1 .. Length (Items) loop
                                 declare
                                    Actor : constant Stabbypossum_JSON.Value :=
                                      Get (Items, I);
                                 begin
                                    if Stabbypossum_JSON.Kind (Actor) = Stabbypossum_JSON.String_Value then
                                       declare
                                          Actor_ID : constant String :=
                                            Get (Actor);
                                       begin
                                          Has_Announce := True;
                                          if not Admire_Object
                                            (Config, ID, Actor_ID, False)
                                          then
                                             Metadata_OK := False;
                                          end if;
                                       end;
                                    end if;
                                 end;
                              end loop;
                           end;
                        end if;

                        if Stabbypossum_JSON.Kind (Liked) = Stabbypossum_JSON.Array_Value then
                           declare
                              Items : constant Stabbypossum_JSON.Value :=
                                Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Liked));
                           begin
                              for I in 1 .. Length (Items) loop
                                 declare
                                    Actor : constant Stabbypossum_JSON.Value :=
                                      Get (Items, I);
                                 begin
                                    if Stabbypossum_JSON.Kind (Actor) = Stabbypossum_JSON.String_Value then
                                       declare
                                          Actor_ID : constant String :=
                                            Get (Actor);
                                       begin
                                          Has_Like := True;
                                          if not Admire_Object
                                            (Config, ID, Actor_ID, True)
                                          then
                                             Metadata_OK := False;
                                          end if;
                                       end;
                                    end if;
                                 end;
                              end loop;
                           end;
                        end if;
                     end;
                  end if;

                  declare
                     Target : constant String := Object_Path (Config, ID);
                     Stem : constant String :=
                       Target (Target'First .. Target'Last - 5);
                     Parent : constant String := In_Reply_To (Obj);
                     Parent_Target : constant String :=
                       (if Parent = "" then "" else Object_Path (Config, Parent));
                  begin
                     Durable := Materialized and then Metadata_OK
                       and then Stabbypossum_FS.Sync_Storage_File_Under
                         (Clean_Basedir, Target)
                       and then Sync_Optional (Cache_Path (User, "private", ID))
                       and then Sync_Optional (Cache_Path (User, "public", ID))
                       and then (if Has_Announce
                         then Stabbypossum_FS.Sync_Storage_File_Under
                           (Clean_Basedir, Stem & "_a.idx")
                         else Sync_Optional (Stem & "_a.idx"))
                       and then (if Has_Like
                         then Stabbypossum_FS.Sync_Storage_File_Under
                           (Clean_Basedir, Stem & "_l.idx")
                         else Sync_Optional (Stem & "_l.idx"))
                       and then Sync_Optional (Stem & "_p.idx")
                       and then (Parent = "" or else Sync_Optional
                         (Parent_Target
                            (Parent_Target'First .. Parent_Target'Last - 5)
                          & "_c.idx"));
                  end;
                  if Stabbypossum_FS_Helpers.Migration_Source_Can_Retire
                    (Destination_Durable => Durable)
                  then
                     pragma Assert
                       (Stabbypossum_FS_Helpers.Migration_Source_Can_Retire
                          (Destination_Durable =>
                             Durable));
                     Stabbypossum_FS.Delete_File (Path);
                  else
                     Log_Upgrade_Item_Retained
                       (UID,
                        Path,
                        (if not Materialized
                         then "legacy-timeline-write-failed"
                         elsif not Metadata_OK
                         then "legacy-timeline-metadata-write-failed"
                         else "legacy-timeline-sync-failed"));
                  end if;
               else
                  Log_Upgrade_Item_Retained
                    (UID, Path, "legacy-timeline-invalid");
               end if;
            exception
               when others =>
                  Log_Upgrade_Item_Retained
                    (UID, Path, "legacy-timeline-exception");
            end;
         end loop;

         Stabbypossum_FS.End_Search (Search);
         Stabbypossum_FS.Delete_Directory (Old_Dir);
      exception
         when others =>
            if Started then
               Stabbypossum_FS.End_Search (Search);
            end if;
      end Upgrade_Old_Timeline;

      procedure Upgrade_Local (UID : String) is
      begin
         Upgrade_Old_Timeline (UID, "local");
      end Upgrade_Local;

      procedure Upgrade_Timeline (UID : String) is
      begin
         Upgrade_Old_Timeline (UID, "timeline");
      end Upgrade_Timeline;

      procedure Set_Layout (Value : Float) is
         Exact : constant Long_Float :=
           (if Value < 2.15 then 2.1
            elsif Value < 2.25 then 2.2
            elsif Value < 2.35 then 2.3
            elsif Value < 2.45 then 2.4
            elsif Value < 2.55 then 2.5
            elsif Value < 2.65 then 2.6
            else 2.7);
      begin
         Layout := Value;
         Stabbypossum_JSON.Set_Field (Config_JSON, "layout", Exact);
         Changed := Changed + 1;
      end Set_Layout;
   begin
      Error := Null_Unbounded_String;

      if Stabbypossum_JSON.Kind (Config_JSON) /= Stabbypossum_JSON.Object_Value then
         Error := To_Unbounded_String
           ("ERROR: cannot parse '" & Config_Path & "'");
         return False;
      end if;

      if Layout > Disk_Layout then
         Error := To_Unbounded_String
           ("ERROR: unknown future version "
            & Ada.Strings.Fixed.Trim (Float'Image (Layout), Ada.Strings.Left));
         return False;
      end if;

      if Layout < 2.0 then
         Error := To_Unbounded_String
           ("ERROR: unsupported old disk layout "
            & Ada.Strings.Fixed.Trim (Float'Image (Layout), Ada.Strings.Left));
         return False;
      end if;

      -- Idempotent bootstrap, not a layout migration: runs on every
      -- upgrade (and, via Bootstrap_Signing_Keystore, on every httpd
      -- startup too) so an existing install gets a master key and its
      -- users' signing keys migrated the first time it runs keystore-
      -- aware code, with no disk-layout bump and no effect once already
      -- done.
      declare
         Keystore_Error : Text;
      begin
         if not Bootstrap_Signing_Keystore (Clean_Basedir, Keystore_Error) then
            Error := Keystore_Error;
            return False;
         end if;
      end;

      if Layout < 2.1 then
         Stabbypossum_FS.Create_Path
           (Ada.Directories.Compose (Clean_Basedir, "object"));
         Set_Layout (2.1);
      end if;

      if Layout < 2.2 then
         For_Each_User (Rename_User_Actors'Access);
         Set_Layout (2.2);
      end if;

      if Layout < 2.3 then
         For_Each_User (Rename_User_Muted'Access);
         Set_Layout (2.3);
      end if;

      if Layout < 2.4 then
         For_Each_User (Create_Public_Private'Access);
         Set_Layout (2.4);
      end if;

      if Layout < 2.5 then
         For_Each_User (Upgrade_Followers'Access);
         Set_Layout (2.5);
      end if;

      if Layout < 2.6 then
         For_Each_User (Upgrade_Local'Access);
         Set_Layout (2.6);
      end if;

      if Layout < 2.7 then
         For_Each_User (Upgrade_Timeline'Access);
         Set_Layout (2.7);
      end if;

      if Changed > 0
        and then not Write_JSON_File (Config_Path, Config_JSON, True)
      then
         return False;
      end if;

      return True;
   exception
      when others =>
         Error := To_Unbounded_String
           ("ERROR: cannot open '" & Config_Path & "'");
         return False;
   end Upgrade_Server;

   function Upgrade_Password_Hash
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String) return Boolean
   is
      User : Stabbypossum_Storage.User;
   begin
      if not Open_User (Config, UID, User) then
         return False;
      end if;

      declare
         Path : constant String :=
           Ada.Directories.Compose (To_String (User.Basedir), "user.json");
         Config_JSON : Stabbypossum_JSON.Value := User_Config (User);
         Fresh : constant String := Hash_New_Password (UID, Password);
      begin
         if Fresh = ""
           or else Stabbypossum_JSON.Kind (Config_JSON)
             /= Stabbypossum_JSON.Object_Value
         then
            return False;
         end if;

         Stabbypossum_JSON.Set_Field (Config_JSON, "passwd", Fresh);
         return Write_JSON_File (Path, Config_JSON, True);
      end;
   exception
      --  A hash that cannot be rewritten is not a failed login: the old
      --  one still works and the next attempt will try again.
      when others =>
         return False;
   end Upgrade_Password_Hash;

   function Reset_Password
     (User     : Stabbypossum_Storage.User;
      Password : out Text) return Boolean
   is
      use Stabbypossum_JSON;
      UID : constant String := To_String (User.UID);
      Clear : constant String := New_Clear_Password;
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
      Config_JSON : Stabbypossum_JSON.Value := User_Config (User);
   begin
      Password := Null_Unbounded_String;

      if Stabbypossum_JSON.Kind (Config_JSON) /= Stabbypossum_JSON.Object_Value then
         return False;
      end if;

      Stabbypossum_JSON.Set_Field (Config_JSON, "passwd", Hash_New_Password (UID, Clear));

      if not Write_JSON_File (Path, Config_JSON, True) then
         return False;
      end if;

      Password := To_Unbounded_String (Clear);
      return True;
   exception
      when others =>
         Password := Null_Unbounded_String;
         return False;
   end Reset_Password;

   --  A reader's decisions on remote accounts are rows of their table,
   --  user/<uid>/policy.  A row with a maximum of 0 is what the client
   --  API and the filters call blocked or muted: "Client Mute" is the
   --  mute, any other reason is the block.
   function Account_Table (User : Stabbypossum_Storage.User) return String is
     (Ada.Directories.Compose (To_String (User.Basedir), "policy"));

   function Account_Block_Row
     (User  : Stabbypossum_Storage.User;
      Actor : String;
      Item  : out Stabbypossum_Remote_Policy_Rows.Row) return Boolean is
   begin
      return Actor /= ""
        and then To_String (User.Basedir) /= ""
        and then Stabbypossum_Remote_Policy_Rows.Active
          (To_String (User.Basedir), Account_Table (User), Actor, Item)
        and then Stabbypossum_Remote_Policy_Rows.Is_Block
          (Item, Instance => False);
   exception
      when others =>
         return False;
   end Account_Block_Row;

   --  A mute is any of the three flags between Direct and None
   --  (doc/flags-five-levels.md): what a client app's mute sets, and what
   --  it reads back as muted.
   function Is_Mute_Level
     (Item : Stabbypossum_Remote_Policy_Rows.Row) return Boolean is
     (not Item.Resurrected
      and then Item.Level in Stabbypossum_Policy_Levels.Fast
                           | Stabbypossum_Policy_Levels.Chill
                           | Stabbypossum_Policy_Levels.Slow);

   function Is_Manually_Muted
     (User : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
      Item : Stabbypossum_Remote_Policy_Rows.Row;
   begin
      return Actor /= ""
        and then To_String (User.Basedir) /= ""
        and then Stabbypossum_Remote_Policy_Rows.Active
          (To_String (User.Basedir), Account_Table (User), Actor, Item)
        and then Is_Mute_Level (Item);
   exception
      when others =>
         return False;
   end Is_Manually_Muted;

   function Is_Automatically_Muted
     (User : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
      Item : Stabbypossum_Remote_Policy_Rows.Row;
   begin
      return Account_Block_Row (User, Actor, Item)
        and then Stabbypossum_Remote_Policy_Rows.Is_Automatic (Item);
   end Is_Automatically_Muted;

   function Is_Muted (User : Stabbypossum_Storage.User; Actor : String)
      return Boolean
   is
   begin
      return Is_Manually_Muted (User, Actor);
   end Is_Muted;

   function Put_Account_Row
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Level  : Stabbypossum_Policy_Levels.Level;
      Origin : String) return Boolean
   is
      Base : constant String := To_String (User.Basedir);
      OK   : Boolean;
   begin
      if Base = "" or else Actor = "" then
         return False;
      end if;
      OK := Stabbypossum_Remote_Policy_Rows.Put
        (Base, Account_Table (User), Actor,
         Level => Level, Origin => Origin, Instance => False);
      if not OK then
         Stabbypossum_Log.Error_XULF
           (Context => "storage.account_row",
            Event   => "row-not-written",
            Reason  => Stabbypossum_Policy_Levels.Name (Level),
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Site    => "xulf-2b7e4c19-5a83-4d6f-9e01-8c3f7a5d2b64",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("origin", Origin)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,actor,origin,retry");
      end if;
      return OK;
   exception
      when others =>
         return False;
   end Put_Account_Row;

   function Remove_Account_Row
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean is
   begin
      return Actor /= ""
        and then Stabbypossum_Remote_Policy_Rows.Remove
          (To_String (User.Basedir), Account_Table (User), Actor);
   exception
      when others =>
         return False;
   end Remove_Account_Row;

   --  What an unblock or an unmute from a client app leaves: no row, or,
   --  when the row holds a purge, the purge on Direct -- a phone must not
   --  drop a deletion somebody asked for.
   function Lift_Account_Row
     (User : Stabbypossum_Storage.User;
      Old  : Stabbypossum_Remote_Policy_Rows.Row) return Boolean
   is
      Item : Stabbypossum_Remote_Policy_Rows.Row := Old;
      OK   : Boolean;
   begin
      if not Old.Purge then
         OK := Remove_Account_Row (User, To_String (Old.Target));
      else
         Item.Level := Stabbypossum_Policy_Levels.Direct;
         Item.Changed := Stabbypossum_Remote_Policy_Rows.Now_Seconds;
         OK := Stabbypossum_Remote_Policy_Rows.Save
           (To_String (User.Basedir), Account_Table (User), Item);
      end if;
      if not OK then
         Stabbypossum_Log.Error_XULF
           (Context => "storage.account_row",
            Event   => "row-not-lifted",
            Reason  => "write-failed",
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 3,
            Site    => "xulf-9d4e2a71-6b3c-4f85-a1d0-3e7c5b9f2a48",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", To_String (Old.Target))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,actor,retry");
      end if;
      return OK;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "storage.account_row",
            Event   => "row-not-lifted",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 5,
            Extra   =>
              Stabbypossum_Log.Field ("actor", To_String (Old.Target))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "actor,retry");
         return False;
   end Lift_Account_Row;


   function Account_Health_Path
     (User  : Stabbypossum_Storage.User;
      Actor : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (User.Basedir), "account-health"),
         MD5_Hex (Actor) & ".json"));

   function Mute_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Origin : String := "client") return Boolean
   is
      Base   : constant String := To_String (User.Basedir);
      Locked : Boolean := False;
      OK     : Boolean := True;
      Old    : Stabbypossum_Remote_Policy_Rows.Row;
      Now    : constant Natural := Stabbypossum_Remote_Policy_Rows.Now_Seconds;
      Had    : Boolean;
   begin
      if Base = "" or else Actor = "" then
         return False;
      end if;
      Account_Block_Mutex.Acquire;
      Locked := True;
      --  A mute is Slow; it never softens None, which only an unblock lifts.
      Had := Stabbypossum_Remote_Policy_Rows.Active
        (Base, Account_Table (User), Actor, Old);
      if not (Had and then Old.Level = Stabbypossum_Policy_Levels.None) then
         OK := Stabbypossum_Remote_Policy_Rows.Save
           (Base, Account_Table (User),
            (Target      => To_Unbounded_String (Actor),
             Level       => Stabbypossum_Policy_Levels.Slow,
             Origin      => To_Unbounded_String (Origin),
             Resurrected => False,
             Created     => (if Had then Old.Created else Now),
             Changed     => Now,
             Purge       => Had and then Old.Purge,
             Purged      => (if Had then Old.Purged else 0)));
         if not OK then
            Stabbypossum_Log.Error_XULF
              (Context => "storage.account_row",
               Event   => "row-not-written",
               Reason  => "Slow",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 4,
               Site    => "xulf-5e8b1c47-2d9a-4a63-b7f0-6c2e8d4a1b95",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("origin", Origin)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,actor,origin,retry");
         end if;
      end if;
      OK := OK and then Stabbypossum_FS.Delete_File_Under
        (Base, Account_Health_Path (User, Actor));
      Account_Block_Mutex.Release;
      Locked := False;
      return OK;
   exception
      when others =>
         if Locked then
            Account_Block_Mutex.Release;
         end if;
         return False;
   end Mute_Actor;

   function Unmute_Actor
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
      Base   : constant String := To_String (User.Basedir);
      Locked : Boolean := False;
      OK     : Boolean;
      Old    : Stabbypossum_Remote_Policy_Rows.Row;
   begin
      if Base = "" or else Actor = "" then
         return False;
      end if;
      Account_Block_Mutex.Acquire;
      Locked := True;
      --  Only Fast, Chill or Slow is lifted; None stays.
      OK := (not (Stabbypossum_Remote_Policy_Rows.Active
                    (Base, Account_Table (User), Actor, Old)
                  and then Is_Mute_Level (Old))
             or else Lift_Account_Row (User, Old))
        and then Stabbypossum_FS.Delete_File_Under
          (Base, Account_Health_Path (User, Actor));
      Account_Block_Mutex.Release;
      Locked := False;
      return OK;
   exception
      when others =>
         if Locked then
            Account_Block_Mutex.Release;
         end if;
         return False;
   end Unmute_Actor;

   --  The targets of the reader's rows that Keep says yes to.
   function Account_Rows_Where
     (User : Stabbypossum_Storage.User;
      Keep : not null access function
        (Item : Stabbypossum_Remote_Policy_Rows.Row) return Boolean)
      return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;

      procedure Visit (Item : Stabbypossum_Remote_Policy_Rows.Row) is
      begin
         if Keep (Item) then
            Stabbypossum_JSON.Append
              (Result, Stabbypossum_JSON.Create (To_String (Item.Target)));
         end if;
      end Visit;
   begin
      if To_String (User.Basedir) /= ""
        and then not Stabbypossum_Remote_Policy_Rows.Scan
          (To_String (User.Basedir), Account_Table (User), Visit'Access)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "storage.account_row",
            Event   => "table-unreadable",
            Reason  => "scan-failed",
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 2,
            Site    => "xulf-6c1d8e3a-4f92-47b5-a0e8-1d9b3c7f5a26",
            Extra   =>
              Stabbypossum_Log.Field ("path", Account_Table (User))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "path,retry");
      end if;
      return Result;
   exception
      when others =>
         return Result;
   end Account_Rows_Where;

   function Is_Client_Mute_Row
     (Item : Stabbypossum_Remote_Policy_Rows.Row) return Boolean is
     (Is_Mute_Level (Item));

   function Is_Automatic_Block_Row
     (Item : Stabbypossum_Remote_Policy_Rows.Row) return Boolean is
     (Stabbypossum_Remote_Policy_Rows.Is_Block (Item, Instance => False)
      and then Stabbypossum_Remote_Policy_Rows.Is_Automatic (Item));

   --  What a client app reads back as blocked: None.
   function Is_Other_Block_Row
     (Item : Stabbypossum_Remote_Policy_Rows.Row) return Boolean is
     (not Item.Resurrected
      and then Item.Level = Stabbypossum_Policy_Levels.None);

   function Muted_List
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value is
   begin
      return Account_Rows_Where (User, Is_Client_Mute_Row'Access);
   end Muted_List;

   function Automatically_Muted_List
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value is
   begin
      return Account_Rows_Where (User, Is_Automatic_Block_Row'Access);
   end Automatically_Muted_List;

   function Is_Blocked
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
      Item : Stabbypossum_Remote_Policy_Rows.Row;
   begin
      return Account_Block_Row (User, Actor, Item);
   end Is_Blocked;

   function Block_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Origin : String := "client") return Boolean is
   begin
      return Put_Account_Row
        (User, Actor, Stabbypossum_Policy_Levels.None, Origin);
   end Block_Actor;

   function Unblock_Actor
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
      Old : Stabbypossum_Remote_Policy_Rows.Row;
   begin
      --  Only None is lifted; any other flag is left as it is.
      return Actor = ""
        or else To_String (User.Basedir) = ""
        or else not (Stabbypossum_Remote_Policy_Rows.Active
                       (To_String (User.Basedir), Account_Table (User),
                        Actor, Old)
                     and then Old.Level = Stabbypossum_Policy_Levels.None)
        or else Lift_Account_Row (User, Old);
   exception
      when others =>
         return False;
   end Unblock_Actor;

   function Blocked_List
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value is
   begin
      return Account_Rows_Where (User, Is_Other_Block_Row'Access);
   end Blocked_List;

   function Is_Silenced
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
      Item : Stabbypossum_Remote_Policy_Rows.Row;
   begin
      return Account_Block_Row (User, Actor, Item);
   end Is_Silenced;

   function Account_Block_Record
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Event  : Stabbypossum_Account_Block_Helpers.Account_Block_Event)
      return Integer
   is
      use Stabbypossum_JSON;
      use type Stabbypossum_Account_Block_Helpers.Account_Block_Action;
      Base : constant String := To_String (User.Basedir);
      Digest : constant String := MD5_Hex (Actor);
      Stats_Dir : constant String :=
        Ada.Directories.Compose (Base, "account-health");
      Stats_Path : constant String :=
        Ada.Directories.Compose (Stats_Dir, Digest & ".json");
      Actor_Host : constant String := Instance_Hostname (Actor);
      Local_Host : constant String := Instance_Hostname (To_String (User.Actor));
      Target_Valid : constant Boolean :=
        Stabbypossum_String_Helpers.Is_HTTP_URL (Actor)
        and then Actor_Host /= ""
        and then Local_Host /= ""
        and then Actor_Host /= Local_Host;
      Instance_Blocked : constant Boolean :=
        Target_Valid and then Is_Instance_Blocked (Config, Actor);
      Rejections_Before : Natural := 0;
      Rejections_After : Natural := 0;
      Manually_Blocked : Boolean := False;
      Automatically_Blocked : Boolean := False;
      Action : Stabbypossum_Account_Block_Helpers.Account_Block_Action :=
        Stabbypossum_Account_Block_Helpers.Keep_State;
      Locked : Boolean := False;
      Result : Integer := 0;

      function Event_Name return String is
      begin
         case Event is
            when Stabbypossum_Account_Block_Helpers.Delivery_Accepted =>
               return "delivery-accepted";
            when Stabbypossum_Account_Block_Helpers.Delivery_Block_Rejected =>
               return "delivery-block-rejected";
            when Stabbypossum_Account_Block_Helpers.Remote_Block =>
               return "remote-block";
            when Stabbypossum_Account_Block_Helpers.Remote_Unblock =>
               return "remote-unblock";
            when Stabbypossum_Account_Block_Helpers.Follow_Maturity_Failed =>
               return "follow-maturity-failed";
         end case;
      end Event_Name;

      function Action_Name return String is
      begin
         case Action is
            when Stabbypossum_Account_Block_Helpers.Keep_State =>
               return "keep-state";
            when Stabbypossum_Account_Block_Helpers.Reset_Rejections =>
               return "reset-rejections";
            when Stabbypossum_Account_Block_Helpers.Increment_Rejections =>
               return "increment-rejections";
            when Stabbypossum_Account_Block_Helpers.Create_Automatic_Block =>
               return "create-automatic-block";
            when Stabbypossum_Account_Block_Helpers.Remove_Automatic_Block =>
               return "remove-automatic-block";
         end case;
      end Action_Name;
   begin
      if Base = "" or else Actor = "" then
         return -1;
      end if;

      Account_Block_Mutex.Acquire;
      Locked := True;

      if Stabbypossum_FS.Exists_Under (Base, Stats_Path) then
         begin
            declare
               Stats : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Read
                 (Stabbypossum_FS.Read_Text_File_Under (Base, Stats_Path));
            begin
               if Stabbypossum_JSON.Kind (Stats) = Stabbypossum_JSON.Object_Value
                 and then Stabbypossum_JSON.Has_Field (Stats, "rejections")
                 and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Stats, "rejections")) =
                   Stabbypossum_JSON.Integer_Value
                 and then Integer'(Stabbypossum_JSON.Get (Stats, "rejections")) >= 0
               then
                  Rejections_Before :=
                    Natural (Integer'(Stabbypossum_JSON.Get (Stats, "rejections")));
               end if;
            end;
         exception
            when others =>
               Rejections_Before := 0;
         end;
      end if;

      Rejections_After :=
        Stabbypossum_Account_Block_Helpers.Next_Rejection_Count
          (Rejections_Before, Event);
      Automatically_Blocked := Is_Automatically_Muted (User, Actor);
      Manually_Blocked :=
        not Automatically_Blocked and then Is_Silenced (User, Actor);
      Action := Stabbypossum_Account_Block_Helpers.Select_Action
        (Event                 => Event,
         Rejections_After      => Rejections_After,
         Target_Valid          => Target_Valid,
         Instance_Blocked      => Instance_Blocked,
         Manually_Blocked      => Manually_Blocked,
         Automatically_Blocked => Automatically_Blocked);

      case Action is
         when Stabbypossum_Account_Block_Helpers.Keep_State =>
            null;
         when Stabbypossum_Account_Block_Helpers.Reset_Rejections =>
            --  Accepted after refusals or a failed follow: the row the
            --  code wrote for them is resurrected.
            if not Stabbypossum_FS.Delete_File_Under (Base, Stats_Path)
              or else not Stabbypossum_Remote_Policy_Rows.Resurrect
                (Base, Account_Table (User), Actor)
            then
               Result := -1;
            end if;
         when Stabbypossum_Account_Block_Helpers.Increment_Rejections =>
            declare
               Stats : Stabbypossum_JSON.Value := Create_Object;
            begin
               Stabbypossum_JSON.Set_Field (Stats, "actor", Actor);
               Stabbypossum_JSON.Set_Field (Stats, "rejections", Integer (Rejections_After));
               if not Stabbypossum_FS.Create_Path_Under (Base, Stats_Dir)
                 or else not Stabbypossum_FS.Write_Text_File_Under
                   (Base,
                    Stats_Path,
                    Stabbypossum_JSON.Write (Stats))
               then
                  Result := -1;
               end if;
            end;
         when Stabbypossum_Account_Block_Helpers.Create_Automatic_Block =>
            if not Put_Account_Row
                (User, Actor, Stabbypossum_Policy_Levels.None, Event_Name)
              or else not Stabbypossum_FS.Delete_File_Under (Base, Stats_Path)
            then
               Result := -1;
            end if;
         when Stabbypossum_Account_Block_Helpers.Remove_Automatic_Block =>
            if not Stabbypossum_Remote_Policy_Rows.Resurrect
                (Base, Account_Table (User), Actor)
              or else not Stabbypossum_FS.Delete_File_Under (Base, Stats_Path)
            then
               Result := -1;
            end if;
      end case;

      Stabbypossum_Log.Debug_XULF
        (Context => "storage.account_block",
         Event   => "automatic-transition",
         Reason  => Event_Name,
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 2690,
         Site    => "xulf-30403886-76b5-43d0-a8b9-3c1191a00b11",
         Extra   =>
           Stabbypossum_Log.Field ("action", Action_Name)
           & Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("actor", Actor)
           & Stabbypossum_Log.Field ("actor-host", Actor_Host)
           & Stabbypossum_Log.Field ("local-host", Local_Host)
           & Stabbypossum_Log.Field ("target-valid", Boolean'Image (Target_Valid))
           & Stabbypossum_Log.Field
             ("instance-blocked", Boolean'Image (Instance_Blocked))
           & Stabbypossum_Log.Field
             ("manual-before", Boolean'Image (Manually_Blocked))
           & Stabbypossum_Log.Field
             ("automatic-before", Boolean'Image (Automatically_Blocked))
           & Stabbypossum_Log.Field ("rejections-before", Rejections_Before)
           & Stabbypossum_Log.Field ("rejections-after", Rejections_After)
           & Stabbypossum_Log.Field
             ("threshold",
              Stabbypossum_Account_Block_Helpers.Auto_Block_Rejection_Threshold)
           & Stabbypossum_Log.Field ("result", Result)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,actor-host,local-host,target-valid,"
           & "instance-blocked,manual-before,automatic-before,"
           & "rejections-before,rejections-after,threshold,result,retry");

      Account_Block_Mutex.Release;
      Locked := False;
      return Result;
   exception
      when others =>
         if Locked then
            Account_Block_Mutex.Release;
         end if;
         return -1;
   end Account_Block_Record;

   function Contact_List
     (User  : Stabbypossum_Storage.User;
      Cache : String) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), Cache);
      Search : Stabbypossum_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Started : Boolean := False;
   begin
      if Cache /= "followers" and then Cache /= "following" then
         return Result;
      end if;

      if not Stabbypossum_FS.Exists (Dir) then
         return Result;
      end if;

      Stabbypossum_FS.Start_Search
        (Search, Dir, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      Started := True;

      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Ent);

         declare
            Path : constant String := Ada.Directories.Full_Name (Ent);
            Item : constant Stabbypossum_JSON.Value := Read (Read_File (Path));
            Actor : constant String :=
              (if Cache = "following"
               then
                 (if String_Field (Item, "type") = "Accept"
                  then String_Field (Item, "actor")
                  else "")
               else String_Field (Item, "id"));
         begin
            if Actor /= "" then
               Append (Result, Create (Actor));
            end if;
         exception
            when others =>
               null;
         end;
      end loop;

      Stabbypossum_FS.End_Search (Search);
      return Result;
   exception
      when others =>
         if Started then
            Stabbypossum_FS.End_Search (Search);
         end if;
         return Result;
   end Contact_List;

   function Is_Hidden (User : Stabbypossum_Storage.User; ID : String)
      return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (User.Basedir), "hidden"),
           MD5_Hex (ID));
   begin
      return Stabbypossum_FS.Exists (Path);
   end Is_Hidden;

   function Hide_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean
   is
      use Stabbypossum_JSON;
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "hidden");
      Path : constant String :=
        Ada.Directories.Compose (Dir, MD5_Hex (ID));
      Children : constant Stabbypossum_JSON.Value := Object_Children (Config, ID);
      Success : Boolean := True;
   begin
      Stabbypossum_FS.Create_Path (Dir);
      if not Write_Text_File (Path, ID) then
         return False;
      end if;

      if Stabbypossum_JSON.Kind (Children) = Stabbypossum_JSON.Array_Value then
         declare
            Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Children);
         begin
            for Index in 1 .. Length (Items) loop
               declare
                  Ref : constant Stabbypossum_JSON.Value := Get (Items, Index);
                  Child : Stabbypossum_JSON.Value;
               begin
                  if Stabbypossum_JSON.Kind (Ref) = Stabbypossum_JSON.String_Value
                    and then Get_Object
                      (Config, String'(Stabbypossum_JSON.Get (Ref)), Child)
                  then
                     declare
                        Child_ID : constant String := String_Field (Child, "id");
                     begin
                        if Child_ID /= ""
                          and then not Hide_Object
                            (Config, User, Child_ID)
                        then
                           Success := False;
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
      end if;

      return Success;
   exception
      when others =>
         return False;
   end Hide_Object;

   function Cache_Path
     (User      : Stabbypossum_Storage.User;
      Cache_Dir : String;
      ID        : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (User.Basedir), Cache_Dir),
         MD5_Hex (ID) & ".json");
   end Cache_Path;

   function Following_Actor_Cache_Path
     (User  : Stabbypossum_Storage.User;
      Actor : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (User.Basedir), "following"),
         MD5_Hex (Actor) & "_a.json");
   end Following_Actor_Cache_Path;

   function Get_Following_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Object : out Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Path : constant String := Following_Actor_Cache_Path (User, Actor);
   begin
      Object := Stabbypossum_JSON.Create_Null;

      if Actor = "" or else not Stabbypossum_FS.Exists (Path) then
         return False;
      end if;

      Object := Read (Read_File (Path));
      return Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value;
   exception
      when others =>
         Object := Stabbypossum_JSON.Create_Null;
         return False;
   end Get_Following_Actor;

   function Object_Path
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return String
   is
   begin
      return Object_Path_By_MD5 (Config, MD5_Hex (ID));
   end Object_Path;

   function Object_Path_By_MD5
     (Config : Stabbypossum_Server_Config.Server_Config;
      MD5    : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (Config.Basedir), "object"),
         MD5 & ".json");
   end Object_Path_By_MD5;

   function User_Cache_File_Exists
     (UDir  : String;
      Cache : String;
      MD5   : String) return Boolean
   is
   begin
      return Stabbypossum_FS.Exists
        (Ada.Directories.Compose
           (Ada.Directories.Compose (UDir, Cache), MD5 & ".json"));
   end User_Cache_File_Exists;

   function User_Cache_Reference_Exists_By_MD5
     (UDir : String;
      MD5  : String) return Boolean
   is
   begin
      return User_Cache_File_Exists (UDir, "private", MD5)
        or else User_Cache_File_Exists (UDir, "public", MD5)
        or else User_Cache_File_Exists (UDir, "pinned", MD5)
        or else User_Cache_File_Exists (UDir, "bookmark", MD5)
        or else User_Cache_File_Exists (UDir, "admire", MD5)
        or else User_Cache_File_Exists (UDir, "draft", MD5)
        or else User_Cache_File_Exists (UDir, "sched", MD5)
        or else User_Cache_File_Exists (UDir, "followers", MD5)
        or else User_Cache_File_Exists (UDir, "following", MD5);
   end User_Cache_Reference_Exists_By_MD5;

   function Timeline_Reference_Exists_By_MD5
     (Config : Stabbypossum_Server_Config.Server_Config;
      MD5    : String) return Boolean
   is
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search    : Stabbypossum_FS.Search_Type;
      Ent       : Ada.Directories.Directory_Entry_Type;
      Started   : Boolean := False;
   begin
      if not Stabbypossum_FS.Exists (User_Root) then
         return False;
      end if;

      Stabbypossum_FS.Start_Search
        (Search, User_Root, "*",
         [Ada.Directories.Directory => True, others => False]);
      Started := True;

      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Ent);
         declare
            UDir : constant String := Ada.Directories.Full_Name (Ent);
         begin
            if Ada.Directories.Simple_Name (Ent) /= "."
              and then Ada.Directories.Simple_Name (Ent) /= ".."
              and then User_Cache_Reference_Exists_By_MD5 (UDir, MD5)
            then
               Stabbypossum_FS.End_Search (Search);
               return True;
            end if;
         end;
      end loop;

      Stabbypossum_FS.End_Search (Search);
      return False;
   exception
      when others =>
         if Started then
            Stabbypossum_FS.End_Search (Search);
         end if;

         return False;
   end Timeline_Reference_Exists_By_MD5;

   function Write_JSON_File
     (Path  : String;
      Value : Stabbypossum_JSON.Value;
      Overwrite : Boolean := False) return Boolean
   is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
      Text : constant String :=
        Stabbypossum_JSON.Write (Value) & ASCII.LF;
   begin
      return Stabbypossum_FS.Write_Text_File_Under
        (Root, Path, Text, Overwrite => Overwrite);
   end Write_JSON_File;

   function Write_Text_File
     (Path  : String;
      Value : String) return Boolean
   is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Write_Text_File_Under
        (Root, Path, Value & ASCII.LF);
   end Write_Text_File;

   function Delete_File_If_Exists (Path : String) return Boolean is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Delete_File_Under (Root, Path);
   end Delete_File_If_Exists;

   function Read_Index_Contains_Unlocked
     (Path  : String;
      Value : String) return Boolean
   is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      if not Stabbypossum_FS.Exists_Under (Root, Path) then
         return False;
      end if;

      declare
         Text : constant String := Stabbypossum_FS.Read_Text_File_Under (Root, Path);
         Line_First : Positive := Text'First;
      begin
         if Text = "" then
            return False;
         end if;

         for Index in Text'Range loop
            if Text (Index) = ASCII.LF then
               if Index > Line_First
                 and then Text (Line_First .. Index - 1) = Value
               then
                  return True;
               elsif Index = Line_First and then Value = "" then
                  return True;
               end if;

               if Index < Text'Last then
                  Line_First := Index + 1;
               end if;
            end if;
         end loop;

         if Line_First <= Text'Last
           and then Text (Line_First .. Text'Last) = Value
         then
            return True;
         end if;
      end;

      return False;
   exception
      when others =>
         return False;
   end Read_Index_Contains_Unlocked;


   function Append_Index
     (Path  : String;
      Value : String) return Boolean
   is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      if Read_Index_Contains_Unlocked (Path, Value) then
         return True;
      end if;

      return Stabbypossum_FS.Append_Line_Under (Root, Path, Value);
   end Append_Index;

   function Delete_Index
     (Path  : String;
      Value : String) return Boolean
   is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Delete_Line_Under (Root, Path, Value);
   end Delete_Index;

   function Is_Follower (User : Stabbypossum_Storage.User; Actor : String)
      return Boolean
   is
   begin
      return Stabbypossum_FS.Exists (Cache_Path (User, "followers", Actor));
   end Is_Follower;

   function Is_Following (User : Stabbypossum_Storage.User; Actor : String)
      return Boolean
   is
   begin
      return Stabbypossum_FS.Exists (Cache_Path (User, "following", Actor));
   end Is_Following;

   function Add_Follower
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean
   is
      use Stabbypossum_JSON;
      Actor_Object : Stabbypossum_JSON.Value;
      Index_Path   : constant String :=
        Ada.Directories.Compose
          (To_String (User.Basedir), "followers.idx");
   begin
      if not Get_Object (Config, Actor, Actor_Object) then
         Actor_Object := Create_Object;
         Stabbypossum_JSON.Set_Field (Actor_Object, "id", Actor);
         Actor_Object
           := Stabbypossum_JSON.With_Field (Actor_Object, "type", Stabbypossum_JSON.Create ("Person"));
      end if;

      return Write_JSON_File
        (Cache_Path (User, "followers", Actor), Actor_Object)
        and then Append_Index (Index_Path, Actor);
   end Add_Follower;

   function Delete_Follower
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
      Index_Path : constant String :=
        Ada.Directories.Compose
          (To_String (User.Basedir), "followers.idx");
   begin
      return Delete_File_If_Exists (Cache_Path (User, "followers", Actor))
        and then Delete_Index (Index_Path, Actor);
   end Delete_Follower;

   function Add_Following
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Actor   : String;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Existing     : Stabbypossum_JSON.Value;
      Actor_Object : Stabbypossum_JSON.Value;
   begin
      if Get_Following (User, Actor, Existing)
        and then String_Field (Existing, "type") = "Accept"
      then
         return True;
      end if;

      if not Get_Object (Config, Actor, Actor_Object) then
         Actor_Object := Create_Object;
         Stabbypossum_JSON.Set_Field (Actor_Object, "id", Actor);
         Actor_Object
           := Stabbypossum_JSON.With_Field (Actor_Object, "type", Stabbypossum_JSON.Create ("Person"));
      end if;

      --  Both are rewritten: the Accept replaces the Follow, and the copy
      --  of the actor written with the Follow is replaced by the actor as
      --  it is now.  The copy used to refuse to be overwritten, so every
      --  Accept failed once and was confirmed only by its retry.
      return Write_JSON_File
        (Cache_Path (User, "following", Actor), Message, True)
        and then Write_JSON_File
          (Following_Actor_Cache_Path (User, Actor), Actor_Object, True);
   end Add_Following;

   function Following_Path
     (User  : Stabbypossum_Storage.User;
      Actor : String) return String is
     (Cache_Path (User, "following", Actor));

   function Refresh_Following_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Object : Stabbypossum_JSON.Value) return Boolean is
   begin
      if Actor = "" or else not Is_Following (User, Actor)
        or else Stabbypossum_JSON.Kind (Object) /= Stabbypossum_JSON.Object_Value
        or else String_Field (Object, "id") /= Actor
      then
         return True;
      end if;
      return Write_JSON_File
        (Following_Actor_Cache_Path (User, Actor), Object, Overwrite => True);
   end Refresh_Following_Actor;

   function Get_Following
     (User    : Stabbypossum_Storage.User;
      Actor   : String;
      Message : out Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Path : constant String := Cache_Path (User, "following", Actor);
   begin
      Message := Stabbypossum_JSON.Create_Null;

      if not Stabbypossum_FS.Exists (Path) then
         return False;
      end if;

      Message := Read (Read_File (Path));
      return Stabbypossum_JSON.Kind (Message) = Stabbypossum_JSON.Object_Value;
   exception
      when others =>
         Message := Stabbypossum_JSON.Create_Null;
         return False;
   end Get_Following;

   function Delete_Following
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
   begin
      return Delete_File_If_Exists (Cache_Path (User, "following", Actor))
        and then Delete_File_If_Exists
          (Following_Actor_Cache_Path (User, Actor));
   end Delete_Following;

   function Add_Pending_Follower
     (User    : Stabbypossum_Storage.User;
      Actor   : String;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
   begin
      return Write_JSON_File (Cache_Path (User, "pending", Actor), Message);
   end Add_Pending_Follower;

   function Is_Pending_Follower
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
   begin
      return Stabbypossum_FS.Exists (Cache_Path (User, "pending", Actor));
   end Is_Pending_Follower;

   function Delete_Pending_Follower
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
   begin
      return Delete_File_If_Exists (Cache_Path (User, "pending", Actor));
   end Delete_Pending_Follower;

   function Tag_Index
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Tags   : constant Stabbypossum_JSON.Value :=
        (if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
          and then Stabbypossum_JSON.Has_Field
          (Object, "tag")
         then Stabbypossum_JSON.Field (Object, "tag") else Stabbypossum_JSON.Create_Null);
      ID_MD5 : constant String := MD5_Hex (ID);
   begin
      if not Is_Public_To (Object) then
         return True;
      end if;

      if Stabbypossum_JSON.Kind (Tags) = Stabbypossum_JSON.Array_Value then
         declare
            Arr : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Tags);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Tag  : constant Stabbypossum_JSON.Value := Get (Arr, Index);
                  Name : constant String :=
                    Lower (Strip_Leading_Tag_Marks (String_Field (Tag, "name")));
               begin
                  if Stabbypossum_JSON.Kind (Tag) = Stabbypossum_JSON.Object_Value
                    and then String_Field (Tag, "type") = "Hashtag"
                    and then Name /= ""
                  then
                     declare
                        Tag_MD5 : constant String := MD5_Hex (Name);
                        Dir     : constant String :=
                          Ada.Directories.Compose
                            (Ada.Directories.Compose
                               (To_String (Config.Basedir), "tag"),
                             Tag_MD5 (Tag_MD5'First .. Tag_MD5'First + 1));
                        Path    : constant String :=
                          Ada.Directories.Compose (Dir, Tag_MD5 & ".idx");
                     begin
                        if not Append_Index (Path, ID_MD5)
                          or else not Write_Text_File
                            (Path (Path'First .. Path'Last - 4) & ".tag",
                             Name)
                        then
                           return False;
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
      end if;

      return True;
   end Tag_Index;

   function Store_Object
     (Config    : Stabbypossum_Server_Config.Server_Config;
      ID        : String;
      Object    : Stabbypossum_JSON.Value;
      Overwrite : Boolean) return Boolean;

   function Add_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean
   is
   begin
      return Store_Object (Config, ID, Object, False);
   end Add_Object;

   function Is_Placeholder (Object : Stabbypossum_JSON.Value) return Boolean is
     (Stabbypossum_Legacy_Fields.Has (Object, Placeholder_Field));

   function Is_Placeholder_Actor
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String) return Boolean
   is
      Stored : Stabbypossum_JSON.Value;
   begin
      return Get_Object (Config, Actor, Stored) and then Is_Placeholder (Stored);
   end Is_Placeholder_Actor;

   function Ensure_Placeholder_Actor
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String) return Boolean
   is
      Stub : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
   begin
      if Actor = ""
        or else Actor'Length > Stabbypossum_URL_Helpers.Max_URL_Length
        or else not Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (Actor)
      then
         return False;
      elsif Object_Exists (Config, Actor) then
         return True;
      end if;

      declare
         URL  : constant String (1 .. Actor'Length) := Actor;
         Name : constant String := Stabbypossum_URL_Helpers.Last_URL_Component (URL);
      begin
         Stabbypossum_JSON.Set_Field
           (Stub, "@context", "https://www.w3.org/ns/activitystreams");
         Stabbypossum_JSON.Set_Field (Stub, "id", Actor);
         Stabbypossum_JSON.Set_Field (Stub, "type", "Person");
         Stabbypossum_JSON.Set_Field (Stub, "preferredUsername", Name);
         Stabbypossum_JSON.Set_Field (Stub, "url", Actor);
         Stabbypossum_JSON.Set_Field (Stub, Placeholder_Field, True);
      end;
      return Add_Object (Config, Actor, Stub) or else Object_Exists (Config, Actor);
   exception
      when others =>
         return False;
   end Ensure_Placeholder_Actor;

   function Overwrite_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean
   is
   begin
      return Store_Object (Config, ID, Object, True);
   end Overwrite_Object;

   function Overwrite_Object_Durable
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
      Text : constant String :=
        Stabbypossum_JSON.Write (Object) & ASCII.LF;
   begin
      if ID = ""
        or else Stabbypossum_JSON.Kind (Object) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Root      => To_String (Config.Basedir),
           Path      => Path,
           Value     => Text,
           Overwrite => True)
      then
         return False;
      end if;
      return Tag_Index (Config, ID, Object);
   exception
      when others =>
         return False;
   end Overwrite_Object_Durable;

   function Store_Object
     (Config    : Stabbypossum_Server_Config.Server_Config;
      ID        : String;
      Object    : Stabbypossum_JSON.Value;
      Overwrite : Boolean) return Boolean
   is
      Path     : constant String := Object_Path (Config, ID);
      Parent   : constant String := In_Reply_To (Object);
      Parent_Path : constant String :=
        (if Parent = "" then "" else Object_Path (Config, Parent));
      Author   : constant String :=
        (if String_Field (Object, "attributedTo") /= ""
         then String_Field (Object, "attributedTo")
         else String_Field (Object, "actor"));
   begin
      --  Whatever road brings it -- a thread read again, a parent, a
      --  search -- a post or an actor under a row with Purge is not
      --  written, and the caller goes on as if it had been.
      if Stabbypossum_Purge.Covers (Config, ID)
        or else Stabbypossum_Purge.Covers (Config, Author)
      then
         Stabbypossum_Log.Info_XULF
           (Context => "storage.object",
            Event   => "not-stored",
            Reason  => "purged-source",
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Site    => "xulf-4902af64-3c56-462a-a2cd-215d7ebadb49",
            Extra   =>
              Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "object-id,retry");
         return True;
      end if;

      --  Nor a post the administrator erased: what keeps it out is the
      --  tombstone in its place, and this.
      if Is_Erased (Config, ID) then
         Stabbypossum_Log.Info_XULF
           (Context => "storage.object",
            Event   => "not-stored",
            Reason  => "erased-post",
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 2,
            Site    => "xulf-7497f8e2-1b74-4673-9a59-8f2bf3fc66e2",
            Extra   =>
              Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "object-id,retry");
         return True;
      end if;

      if not Write_JSON_File (Path, Object, Overwrite) then
         return False;
      end if;

      if not Tag_Index (Config, ID, Object) then
         return False;
      end if;

      if Parent /= "" then
         if not Append_Index
           (Parent_Path (Parent_Path'First .. Parent_Path'Last - 5)
            & "_c.idx",
            ID)
           or else not Append_Index
             (Path (Path'First .. Path'Last - 5) & "_p.idx", Parent)
         then
            return False;
         end if;
      end if;

      return True;
   end Store_Object;

   function Object_Exists
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
   begin
      return Stabbypossum_FS.Exists (Object_Path (Config, ID));
   end Object_Exists;

   function Probe_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Object_Probe_Status
   is
   begin
      if ID = "" then
         return Object_Missing;
      end if;
      return Stabbypossum_FS.Probe_Path_Under
        (To_String (Config.Basedir), Object_Path (Config, ID));
   exception
      when others =>
         return Object_Indeterminate;
   end Probe_Object;

   function Object_Age_Seconds
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Duration
   is
      Path : constant String := Object_Path (Config, ID);
   begin
      if not Stabbypossum_FS.Exists (Path) then
         return 10.0 * 365.0 * 24.0 * 60.0 * 60.0;
      end if;

      return Ada.Calendar.Clock - Stabbypossum_FS.Modification_Time (Path);
   exception
      when others =>
         return 10.0 * 365.0 * 24.0 * 60.0 * 60.0;
   end Object_Age_Seconds;

   function Object_Touch
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
      Data : Stabbypossum_JSON.Value;
   begin
      if not Stabbypossum_FS.Exists (Path) then
         return False;
      end if;

      Data := Stabbypossum_JSON.Read (Read_File (Path));
      return Write_JSON_File (Path, Data, True);
   exception
      when others =>
         return False;
   end Object_Touch;

   function Timeline_Touch
     (User : Stabbypossum_Storage.User) return Boolean
   is
      pragma Unreferenced (User);
   begin
      --  Materialized generations are advanced only by local_delivery.
      --  Keeping the old legacy-index mtime hook would be a post-cutover
      --  timeline writer.
      return True;
   end Timeline_Touch;

   function Actor_Failure
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String;
      Op     : Natural) return Integer
   is
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (Config.Basedir), "failure"),
           MD5_Hex (Actor));
   begin
      if Actor = "" then
         return 0;
      end if;

      if Op = 0 then
         return (if Stabbypossum_FS.Exists (Path) then -1 else 0);
      elsif Op = 1 then
         if not Stabbypossum_FS.Exists (Path) then
            if not Write_Text_File (Path, Actor) then
               return -1;
            end if;
         end if;
      elsif Op = 2 then
         if Delete_File_If_Exists (Path) then
            null;
         end if;

         return 0;
      end if;

      return 0;
   exception
      when others =>
         return -1;
   end Actor_Failure;

   function Get_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : out Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Path : constant String := Object_Path (Config, ID);
   begin
      Object := Stabbypossum_JSON.Create_Null;

      if not Stabbypossum_FS.Exists (Path) then
         return False;
      end if;

      Object := Read (Read_File (Path));
      return Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value;
   exception
      when others =>
         Object := Stabbypossum_JSON.Create_Null;
         return False;
   end Get_Object;

   function Get_Object_By_MD5
     (Config : Stabbypossum_Server_Config.Server_Config;
      MD5    : String;
      Object : out Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Path : constant String := Object_Path_By_MD5 (Config, MD5);
   begin
      Object := Stabbypossum_JSON.Create_Null;

      if not Stabbypossum_FS.Exists (Path) then
         return False;
      end if;

      Object := Read (Read_File (Path));
      return Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value;
   exception
      when others =>
         Object := Stabbypossum_JSON.Create_Null;
         return False;
   end Get_Object_By_MD5;

   function Get_Timeline_Object_By_MD5
     (User   : Stabbypossum_Storage.User;
      MD5    : String;
      Object : out Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;

      function Read_Cache (Cache : String) return Boolean is
         Path : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (User.Basedir), Cache),
              Lower (MD5) & ".json");
      begin
         if not Stabbypossum_FS.Exists (Path) then
            return False;
         end if;

         Object := Read (Read_File (Path));
         return Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value;
      exception
         when others =>
            Object := Stabbypossum_JSON.Create_Null;
            return False;
      end Read_Cache;
   begin
      Object := Stabbypossum_JSON.Create_Null;

      if not Is_Hex_String (MD5) then
         return False;
      end if;

      return Read_Cache ("private") or else Read_Cache ("public");
   end Get_Timeline_Object_By_MD5;

   function List_Dir (User : Stabbypossum_Storage.User) return String is
   begin
      return Ada.Directories.Compose (To_String (User.Basedir), "list");
   end List_Dir;

   function Lists (User : Stabbypossum_Storage.User)
      return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Dir : constant String := List_Dir (User);
      Search : Stabbypossum_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Started : Boolean := False;
   begin
      if not Stabbypossum_FS.Exists (Dir) then
         return Result;
      end if;

      Stabbypossum_FS.Start_Search
        (Search, Dir, "*.id",
         [Ada.Directories.Ordinary_File => True, others => False]);
      Started := True;

      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Ent);
         declare
            Path : constant String := Ada.Directories.Full_Name (Ent);
            Name : constant String := Ada.Directories.Simple_Name (Ent);
            ID   : constant String := Name (Name'First .. Name'Last - 3);
            Item : Stabbypossum_JSON.Value := Create_Object;
            Lines : constant Line_Vectors.Vector := Read_Text_Lines (Path);
         begin
            if not Lines.Is_Empty then
               Stabbypossum_JSON.Set_Field (Item, "id", ID);
               Stabbypossum_JSON.Set_Field (Item, "name", To_String (Lines.First_Element));
               Append (Result, Item);
            end if;
         exception
            when others =>
               null;
         end;
      end loop;

      Stabbypossum_FS.End_Search (Search);
      return Result;
   exception
      when others =>
         if Started then
            Stabbypossum_FS.End_Search (Search);
         end if;
         return Result;
   end Lists;

   function List_Find
     (User : Stabbypossum_Storage.User;
      Name : String) return String
   is
      use Stabbypossum_JSON;
      Items : constant Stabbypossum_JSON.Value := Lists (User);
   begin
      for Index in 1 .. Length (Items) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
         begin
            if String_Field (Item, "name") = Name then
               return String_Field (Item, "id");
            end if;
         end;
      end loop;

      return "";
   end List_Find;

   function List_Create
     (User : Stabbypossum_Storage.User;
      Name : String) return String
   is
      Existing : constant String := List_Find (User, Name);
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      Elapsed : constant Duration := Ada.Calendar.Clock - Epoch;
      Whole   : Long_Long_Integer := Long_Long_Integer (Elapsed);
   begin
      if Existing /= "" then
         return Existing;
      end if;

      if Duration (Whole) > Elapsed then
         Whole := Whole - 1;
      end if;

      for Offset in 0 .. 99 loop
         declare
            ID : constant String := Hex10 (Whole + Long_Long_Integer (Offset));
            Path : constant String :=
              Ada.Directories.Compose (List_Dir (User), ID & ".id");
         begin
            if not Stabbypossum_FS.Exists (Path) then
               if Write_Text_File (Path, Name) then
                  return ID;
               end if;

               return "";
            end if;
         end;
      end loop;

      return "";
   end List_Create;

   function List_Remove
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
      Base : constant String := Ada.Directories.Compose (List_Dir (User), ID);
   begin
      if not Is_Hex_String (ID) then
         return False;
      end if;

      return Delete_File_If_Exists (Base & ".id")
        and then Delete_File_If_Exists (Base & ".lst")
        and then Delete_File_If_Exists (Base & ".idx")
        and then Delete_File_If_Exists (Base & ".idx.bak");
   end List_Remove;

   function List_Members
     (User : Stabbypossum_Storage.User;
      ID   : String;
      Maximum_Bytes : Natural := 0) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Path : constant String :=
        Ada.Directories.Compose (List_Dir (User), ID & ".lst");
      Lines : Line_Vectors.Vector;
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
   begin
      if not Is_Hex_String (ID) then
         return Result;
      end if;
      Lines := Read_Text_Lines (Path, Maximum_Bytes => Maximum_Bytes);
      if Lines.Is_Empty then
         return Result;
      end if;

      for Cursor in Lines.First_Index .. Lines.Last_Index loop
         declare
            Line : constant String := To_String (Lines.Element (Cursor));
         begin
            if Is_Hex_String (Line) then
               Append (Result, Create (Line));
            end if;
         end;
      end loop;

      return Result;
   exception
      when others =>
         if Maximum_Bytes /= 0 then
            raise;
         end if;
         return Result;
   end List_Members;

   function List_Add_Member
     (User  : Stabbypossum_Storage.User;
      ID    : String;
      Actor : String) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose (List_Dir (User), ID & ".lst");
   begin
      return Is_Hex_String (ID)
        and then Append_Index (Path, MD5_Hex (Actor));
   end List_Add_Member;

   function List_Add_Member_MD5
     (User      : Stabbypossum_Storage.User;
      ID        : String;
      Actor_MD5 : String) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose (List_Dir (User), ID & ".lst");
   begin
      return Is_Hex_String (ID)
        and then Is_Hex_String (Actor_MD5)
        and then Append_Index (Path, Lower (Actor_MD5));
   end List_Add_Member_MD5;

   function List_Delete_Member
     (User  : Stabbypossum_Storage.User;
      ID    : String;
      Actor : String) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose (List_Dir (User), ID & ".lst");
   begin
      return Is_Hex_String (ID)
        and then Delete_Index (Path, MD5_Hex (Actor));
   end List_Delete_Member;

   function List_Delete_Member_MD5
     (User      : Stabbypossum_Storage.User;
      ID        : String;
      Actor_MD5 : String) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose (List_Dir (User), ID & ".lst");
   begin
      return Is_Hex_String (ID)
        and then Is_Hex_String (Actor_MD5)
        and then Delete_Index (Path, Lower (Actor_MD5));
   end List_Delete_Member_MD5;

   function Object_Index
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Suffix : String;
      Maximum_Bytes : Natural := 0) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Path : constant String := Object_Path (Config, ID);
      Idx  : constant String := Path (Path'First .. Path'Last - 5)
        & Suffix;
      Lines : constant Line_Vectors.Vector :=
        Read_Text_Lines (Idx, Maximum_Bytes => Maximum_Bytes);
      Result : Stabbypossum_JSON.Value := Create_Array;
   begin
      if Lines.Is_Empty then
         return Result;
      end if;

      for Cursor in Lines.First_Index .. Lines.Last_Index loop
         declare
            Ref : constant String := To_String (Lines.Element (Cursor));
         begin
            if Ref /= "" then
               Append (Result, Create (Ref));
            end if;
         end;
      end loop;

      return Result;
   exception
      when others =>
         if Maximum_Bytes /= 0 then
            raise;
         end if;
         return Result;
   end Object_Index;

   function Object_Children
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value
   is
   begin
      return Object_Index (Config, ID, "_c.idx");
   end Object_Children;

   function Object_Likes
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value
   is
   begin
      return Object_Index (Config, ID, "_l.idx");
   end Object_Likes;

   function Object_Announces
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Maximum_Bytes : Natural := 0) return Stabbypossum_JSON.Value
   is
   begin
      return Object_Index (Config, ID, "_a.idx", Maximum_Bytes);
   end Object_Announces;

   function Object_Emoji_Reacts
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value
   is
   begin
      return Object_Index (Config, ID, "_e.idx");
   end Object_Emoji_Reacts;

   function Add_Notification_Ref
     (Config   : Stabbypossum_Server_Config.Server_Config;
      ID       : String;
      UID      : String;
      Identity : String) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
   begin
      if not Stabbypossum_Notification_Ref_Helpers.Valid_Ref (UID, Identity) then
         return False;
      end if;

      return Append_Index
        (Path (Path'First .. Path'Last - 5) & "_n.idx",
         Stabbypossum_Notification_Ref_Helpers.Encode (UID, Identity));
   end Add_Notification_Ref;

   function Object_Notification_Refs
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value
   is
   begin
      return Object_Index (Config, ID, "_n.idx");
   end Object_Notification_Refs;

   function Delete_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
   begin
      return Delete_File_If_Exists (Path)
        and then Delete_File_If_Exists
          (Path (Path'First .. Path'Last - 5) & "_l.idx")
        and then Delete_File_If_Exists
          (Path (Path'First .. Path'Last - 5) & "_a.idx")
        and then Delete_File_If_Exists
          (Path (Path'First .. Path'Last - 5) & "_e.idx")
        and then Delete_File_If_Exists
          (Path (Path'First .. Path'Last - 5) & "_c.idx")
        and then Delete_File_If_Exists
          (Path (Path'First .. Path'Last - 5) & "_p.idx")
        and then Delete_File_If_Exists
          (Path (Path'First .. Path'Last - 5) & "_n.idx");
   end Delete_Object;

   function Erased_Path
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (Config.Basedir), "erased"),
         MD5_Hex (ID)));

   function Mark_Erased
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean is
   begin
      return ID /= ""
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Root      => To_String (Config.Basedir),
           Path      => Erased_Path (Config, ID),
           Value     => ID,
           Overwrite => True);
   exception
      when others =>
         return False;
   end Mark_Erased;

   function Is_Erased
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean is
     (ID /= "" and then Stabbypossum_FS.Exists (Erased_Path (Config, ID)));

   function Erased_Since
     (Config : Stabbypossum_Server_Config.Server_Config;
      Since  : Ada.Calendar.Time) return Stabbypossum_JSON.Value
   is
      Base   : constant String := To_String (Config.Basedir);
      Folder : constant String := Ada.Directories.Compose (Base, "erased");
      Found  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;

      procedure One (Path : String) is
      begin
         if Stabbypossum_FS.Modification_Time (Path) >= Since then
            declare
               ID : constant String :=
                 Stabbypossum_FS.Read_Raw_File_Under (Base, Path);
            begin
               if ID /= "" then
                  Stabbypossum_JSON.Append
                    (Found, Stabbypossum_JSON.Create (ID));
               end if;
            end;
         end if;
      exception
         when Error : others =>
            Stabbypossum_Log.Error_XULF
              (Context => "storage.erased",
               Event   => "mark-unreadable",
               Reason  => Ada.Exceptions.Exception_Name (Error),
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "path,retry");
      end One;
   begin
      if Stabbypossum_FS.Exists (Folder)
        and then not Stabbypossum_FS.Scan_Immediate_Files_Under
          (Folder, One'Access)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "storage.erased",
            Event   => "list-failed",
            Reason  => "folder-unreadable",
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("path", Folder)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "path,retry");
      end if;
      return Found;
   end Erased_Since;

   function Delete_Object_Indexes
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
      Stem : constant String := Path (Path'First .. Path'Last - 5);
      --  Each is tried, whatever the one before it did.
      L_OK : constant Boolean := Delete_File_If_Exists (Stem & "_l.idx");
      A_OK : constant Boolean := Delete_File_If_Exists (Stem & "_a.idx");
      E_OK : constant Boolean := Delete_File_If_Exists (Stem & "_e.idx");
      C_OK : constant Boolean := Delete_File_If_Exists (Stem & "_c.idx");
      P_OK : constant Boolean := Delete_File_If_Exists (Stem & "_p.idx");
      N_OK : constant Boolean := Delete_File_If_Exists (Stem & "_n.idx");
   begin
      return L_OK and A_OK and E_OK and C_OK and P_OK and N_OK;
   end Delete_Object_Indexes;

   function Delete_User_Copies
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
      --  Each is tried, whatever the one before it did.
      Private_OK  : constant Boolean := User_Cache_Del (User, ID, "private");
      Public_OK   : constant Boolean := User_Cache_Del (User, ID, "public");
      Admire_OK   : constant Boolean := User_Cache_Del (User, ID, "admire");
      Bookmark_OK : constant Boolean := User_Cache_Del (User, ID, "bookmark");
      Pinned_OK   : constant Boolean := User_Cache_Del (User, ID, "pinned");
      Dislike_OK  : constant Boolean := User_Cache_Del (User, ID, "dislike");
   begin
      return Private_OK and Public_OK and Admire_OK and Bookmark_OK
        and Pinned_OK and Dislike_OK;
   end Delete_User_Copies;

   function Clear_Ignored
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Needle     : String;
      Older_Than : Ada.Calendar.Time;
      Removed    : out Natural) return Boolean
   is
      Base   : constant String := To_String (Config.Basedir);
      Folder : constant String := Ada.Directories.Compose (Base, "ignored");
      All_OK : Boolean := True;

      procedure One (Path : String) is
         Readable : Boolean := True;
      begin
         if Stabbypossum_FS.Modification_Time (Path) < Older_Than
           and then
             (Needle = ""
              or else Stabbypossum_FS.Contains_Under
                (Base, Path, Needle, Readable))
         then
            if Stabbypossum_FS.Durable_Delete_Storage_File_Under (Base, Path)
            then
               Removed := Removed + 1;
            else
               All_OK := False;
               Stabbypossum_Log.Error_XULF
                 (Context => "storage.ignored",
                  Event   => "remove-failed",
                  Reason  => "delete-failed",
                  File    => "src/storage/stabbypossum_storage.adb",
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("path", Path)
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "path,retry");
            end if;
         elsif not Readable then
            All_OK := False;
            Stabbypossum_Log.Error_XULF
              (Context => "storage.ignored",
               Event   => "read-failed",
               Reason  => "unreadable",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 3,
               Extra   =>
                 Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "path,retry");
         end if;
      exception
         when Error : others =>
            All_OK := False;
            Stabbypossum_Log.Error_XULF
              (Context => "storage.ignored",
               Event   => "remove-failed",
               Reason  => Ada.Exceptions.Exception_Name (Error),
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 2,
               Extra   =>
                 Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "path,retry");
      end One;
   begin
      Removed := 0;
      if Stabbypossum_FS.Exists (Folder)
        and then not Stabbypossum_FS.Scan_Immediate_Files_Under
          (Folder, One'Access)
      then
         All_OK := False;
      end if;
      return All_OK;
   exception
      when others =>
         return False;
   end Clear_Ignored;

   function Add_Timeline_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Object : Stabbypossum_JSON.Value;
      Home_Index : Boolean := True;
      Federated_Index : Boolean := True) return Boolean
   is
      Local_OK : constant Boolean := Is_Local_ID (User, ID);
      Public_OK : constant Boolean := Is_Public_To (Object);
      Parent : constant String := In_Reply_To (Object);
      Parent_Local : constant Boolean :=
        Parent /= "" and then Is_Local_ID (User, Parent);
      User_Public_OK : constant Boolean :=
        User_Public_Cache_Required
          (Local_OK, Config.Keep_Replied_Me, Parent_Local);
      Who : constant String :=
        String_Field (Object, "attributedTo", String_Field (Object, "actor"));
      Existing_Object : constant Boolean := Object_Exists (Config, ID);

      function Cache_User_Private (Target_ID : String) return Boolean is
         Target_Object : Stabbypossum_JSON.Value;
      begin
         if not Get_Object (Config, Target_ID, Target_Object) then
            return False;
         end if;

         return Write_JSON_File
           (Cache_Path (User, "private", Target_ID), Target_Object);
      end Cache_User_Private;

      function Cache_User_Public (Target_ID : String) return Boolean is
         Target_Object : Stabbypossum_JSON.Value;
      begin
         if not Get_Object (Config, Target_ID, Target_Object) then
            return False;
         end if;

         return Write_JSON_File
           (Cache_Path (User, "public", Target_ID), Target_Object);
      end Cache_User_Public;
   begin
      if not Existing_Object
        and then not Add_Object (Config, ID, Object)
      then
         return False;
      end if;

      if Home_Index and then not Cache_User_Private (ID) then
         return False;
      end if;

      if Existing_Object and then not Tag_Index (Config, ID, Object) then
         return False;
      end if;

      if Local_OK then
         if not Cache_User_Public (ID) then
            return False;
         end if;

         if Config.Keep_Replied_Posts
           and then Parent /= ""
           and then not Is_Local_ID (User, Parent)
           and then Object_Exists (Config, Parent)
           and then not Cache_User_Public (Parent)
         then
            return False;
         end if;
      elsif User_Public_OK
        and then Parent /= ""
        and then not Cache_User_Public (ID)
      then
         return False;
      end if;

      --  Post-cutover timelines are materialized only by local_delivery;
      --  legacy timeline indices are never dual-written here.

      Stabbypossum_Log.Debug_XULF
        (Context => "storage.timeline",
         Event   => "canonical-stored",
         Reason  => "legacy-timeline-writer-disabled",
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 3536,
         Site    => "xulf-49493ff2-7df4-498f-b3be-9dc7dd838fb5",
         Extra   =>
           Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("id", ID)
           & Stabbypossum_Log.Field ("actor", Who)
           & Stabbypossum_Log.Field ("type", String_Field (Object, "type"))
           & Stabbypossum_Log.Field
             ("home_index", (if Home_Index then "true" else "false"))
           & Stabbypossum_Log.Field
             ("local", (if Local_OK then "true" else "false"))
           & Stabbypossum_Log.Field
             ("public_to", (if Public_OK then "true" else "false"))
           & Stabbypossum_Log.Field
             ("user_public_cache",
              (if User_Public_OK then "true" else "false"))
           & Stabbypossum_Log.Field
             ("federated-delivery-requested",
              (if Public_OK and then Federated_Index
               then "true"
               else "false")),
         Required_Fields =>
           "uid,id,actor,type,home_index,local,public_to,"
           & "user_public_cache,federated-delivery-requested");

      return True;
   end Add_Timeline_Object;

   function Add_Federated_Timeline_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean
   is
      Existing_Object : constant Boolean := Object_Exists (Config, ID);
   begin
      if not Is_Public_To (Object) then
         return True;
      end if;

      if not Existing_Object
        and then not Add_Object (Config, ID, Object)
      then
         return False;
      end if;

      if Existing_Object and then not Tag_Index (Config, ID, Object) then
         return False;
      end if;

      --  The federated local_delivery child owns timeline materialization.

      Stabbypossum_Log.Debug_XULF
        (Context => "storage.timeline",
         Event   => "canonical-stored",
         Reason  => "legacy-federated-writer-disabled",
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 3542,
         Site    => "xulf-28747e7f-7a5c-463c-b6a1-4c2786bb7590",
         Extra   =>
           Stabbypossum_Log.Field ("id", ID)
           & Stabbypossum_Log.Field ("type", String_Field (Object, "type"))
           & Stabbypossum_Log.Field
             ("existing", (if Existing_Object then "true" else "false")),
         Required_Fields => "id,type,existing");

      return True;
   end Add_Federated_Timeline_Object;

   function Schedule_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean
   is
      Ref : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (User.Basedir), "sched"),
           MD5_Hex (ID) & ".json");
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "sched.idx");
      Published : constant String := String_Field (Object, "published");

   begin
      Stabbypossum_JSON.Set_Field (Ref, "id", ID);
      return Overwrite_Object (Config, ID, Object)
        and then Write_JSON_File (Path, Ref, True)
        and then Delete_Index (Index_Path, ID)
        and then Append_Index (Index_Path, ID)
        and then Stabbypossum_Queue_Publisher.Publish_Scheduled
          (To_String (Config.Basedir),
           To_String (User.UID),
           ID,
           Published);
   exception
      when others =>
         return False;
   end Schedule_Object;

   function Store_Draft_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean
   is
      Ref : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (User.Basedir), "draft"),
           MD5_Hex (ID) & ".json");
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "draft.idx");
   begin
      Stabbypossum_JSON.Set_Field (Ref, "id", ID);
      return Overwrite_Object (Config, ID, Object)
        and then Write_JSON_File (Path, Ref, True)
        and then Delete_Index (Index_Path, ID)
        and then Append_Index (Index_Path, ID);
   end Store_Draft_Object;

   function Delete_Scheduled_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (User.Basedir), "sched"),
           MD5_Hex (ID) & ".json");
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "sched.idx");
   begin
      return Delete_File_If_Exists (Path)
        and then Delete_Index (Index_Path, ID);
   end Delete_Scheduled_Object;

   function Delete_Draft_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (User.Basedir), "draft"),
           MD5_Hex (ID) & ".json");
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "draft.idx");
   begin
      return Delete_File_If_Exists (Path)
        and then Delete_Index (Index_Path, ID);
   end Delete_Draft_Object;

   function Is_Draft_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return Stabbypossum_FS.Exists
        (Ada.Directories.Compose
           (Ada.Directories.Compose (To_String (User.Basedir), "draft"),
            MD5_Hex (ID) & ".json"));
   end Is_Draft_Object;

   function Is_Scheduled_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return Stabbypossum_FS.Exists
        (Ada.Directories.Compose
           (Ada.Directories.Compose (To_String (User.Basedir), "sched"),
            MD5_Hex (ID) & ".json"));
   end Is_Scheduled_Object;

   function Probe_Scheduled_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Stabbypossum_FS_Helpers.Path_Probe_Status
   is
      Root : constant String := To_String (User.Basedir);
   begin
      return Stabbypossum_FS.Probe_Path_Under
        (Root,
         Ada.Directories.Compose
           (Ada.Directories.Compose (Root, "sched"), MD5_Hex (ID) & ".json"));
   exception
      when others =>
         return Stabbypossum_FS_Helpers.Probe_Indeterminate;
   end Probe_Scheduled_Object;

   function Store_Static_File
     (User        : Stabbypossum_Storage.User;
      Source_Path : String;
      Name        : String) return Boolean
   is
      Static_Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "static");
      Dest_Path : constant String := Ada.Directories.Compose (Static_Dir, Name);
      Source_Root : constant String :=
        Ada.Directories.Containing_Directory (Source_Path);
   begin
      if Name = ""
        or else Ada.Strings.Fixed.Index (Name, "/") /= 0
        or else Ada.Strings.Fixed.Index (Name, "..") /= 0
      then
         return False;
      end if;

      return Stabbypossum_FS.Copy_File_Under
        (Source_Root => Source_Root,
         Source_Path => Source_Path,
         Target_Root => Static_Dir,
         Target_Path => Dest_Path,
         Overwrite   => True);
   exception
      when others =>
         return False;
   end Store_Static_File;

   function Delete_Timeline_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean
   is
      ID_MD5 : constant String := MD5_Hex (ID);
      Pinned_Index : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "pinned.idx");
      Bookmark_Index : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "bookmark.idx");
   begin
      if not Delete_File_If_Exists (Cache_Path (User, "private", ID))
        or else not Delete_File_If_Exists (Cache_Path (User, "public", ID))
        or else not Delete_File_If_Exists (Cache_Path (User, "pinned", ID))
        or else not Delete_File_If_Exists (Cache_Path (User, "bookmark", ID))
        or else not Delete_Index (Pinned_Index, ID)
        or else not Delete_Index (Bookmark_Index, ID)
      then
         return False;
      end if;

      if Timeline_Reference_Exists_By_MD5 (Config, ID_MD5) then
         return True;
      end if;

      return Delete_Object (Config, ID);
   end Delete_Timeline_Object;

   function User_Cache_Add
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Cache  : String) return Boolean
   is
      Object : Stabbypossum_JSON.Value;
      Path : constant String := Cache_Path (User, Cache, ID);
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), Cache & ".idx");
   begin
      if Stabbypossum_FS.Exists (Path) then
         return False;
      end if;

      if not Get_Object (Config, ID, Object) then
         return False;
      end if;

      return Write_JSON_File (Path, Object, True)
        and then
          (if Cache = "public" or else Cache = "private"
           then True
           else Append_Index (Index_Path, ID));
   end User_Cache_Add;

   function User_Cache_Del
     (User  : Stabbypossum_Storage.User;
      ID    : String;
      Cache : String) return Boolean
   is
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), Cache & ".idx");
   begin
      return Delete_File_If_Exists (Cache_Path (User, Cache, ID))
        and then
          (if Cache = "public" or else Cache = "private"
           then True
           else Delete_Index (Index_Path, ID));
   end User_Cache_Del;

   function Pin_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean
   is
      Actor : constant String := To_String (User.Actor) & "/";
   begin
      if ID'Length < Actor'Length
        or else ID (ID'First .. ID'First + Actor'Length - 1) /= Actor
      then
         return False;
      end if;

      return User_Cache_Add (Config, User, ID, "pinned");
   end Pin_Object;

   function Unpin_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return User_Cache_Del (User, ID, "pinned");
   end Unpin_Object;

   function Bookmark_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean
   is
   begin
      return User_Cache_Add (Config, User, ID, "bookmark");
   end Bookmark_Object;

   function Unbookmark_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return User_Cache_Del (User, ID, "bookmark");
   end Unbookmark_Object;

   function Dislike_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean
   is
   begin
      return User_Cache_Add (Config, User, ID, "dislike");
   end Dislike_Object;

   function Undislike_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return User_Cache_Del (User, ID, "dislike");
   end Undislike_Object;

   function Timeline_Object_Exists
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
      use type Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
      use type Stabbypossum_Local_Delivery.Journal_Recovery_Status;
      Entry_Key : Unbounded_String;
      Status : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
      Records : Natural := 0;
      Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;
   begin
      if ID = "" then
         return False;
      end if;

      --  The durable journal index is the authoritative O(1) membership
      --  view.  A bounded page scan could incorrectly hide a parent older
      --  than the current UI window.
      Stabbypossum_Local_Delivery.Find_Entry_Key
        (Target    => Stabbypossum_Local_Delivery.User_Target
           (User, Stabbypossum_Local_Delivery.Home_Timeline),
         Entry_ID  => ID,
         Object_ID => ID,
         Entry_Key => Entry_Key,
         Status    => Status);
      if Status =
        Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
      then
         Stabbypossum_Local_Delivery.Recover_Journal
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Home_Timeline),
            Records,
            Recovery);
         if Recovery not in
           Stabbypossum_Local_Delivery.Journal_Recovery_Ready
             | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
         then
            return False;
         end if;
         Stabbypossum_Local_Delivery.Find_Entry_Key
           (Target    => Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Home_Timeline),
            Entry_ID  => ID,
            Object_ID => ID,
            Entry_Key => Entry_Key,
            Status    => Status);
      end if;
      return Status in Stabbypossum_Local_Delivery.Entry_Key_Found;
   exception
      when others =>
         return False;
   end Timeline_Object_Exists;

   function Timeline_Top_Level
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Max    : Natural := 256) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      IDs : Stabbypossum_JSON.Value;
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      More : Boolean := False;
      Query : Stabbypossum_Local_Timeline_Query.Query_Status;

      function Contains_Result (ID : String) return Boolean is
      begin
         for Index in 1 .. Length (Result) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Get (Result, Index);
            begin
               if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                 and then String'(Stabbypossum_JSON.Get (Item)) = ID
               then
                  return True;
               end if;
            end;
         end loop;

         return False;
      end Contains_Result;

      function Top_Level (ID : String) return String is
         Current : Unbounded_String := To_Unbounded_String (ID);
         Obj : Stabbypossum_JSON.Value;
      begin
         for Guard in 1 .. 64 loop
            if not Get_Object (Config, To_String (Current), Obj) then
               return To_String (Current);
            end if;

            declare
               Parent : constant String := In_Reply_To (Obj);
            begin
               if Parent = ""
                 or else not Timeline_Object_Exists (User, Parent)
               then
                  return To_String (Current);
               end if;

               Current := To_Unbounded_String (Parent);
            end;
         end loop;

         return To_String (Current);
      end Top_Level;
   begin
      if Max = 0 then
         return Result;
      end if;
      Stabbypossum_Local_Timeline_Query.Read_URIs
        (Target    => Stabbypossum_Local_Delivery.User_Target
           (User, Stabbypossum_Local_Delivery.Home_Timeline),
         Max_Items => Positive'Min
           (Positive (Max), Stabbypossum_Local_Timeline_Query.Max_Query_Items),
         URIs      => IDs,
         Has_More  => More,
         Status    => Query);
      if Query not in Stabbypossum_Local_Timeline_Query.Query_Read
        | Stabbypossum_Local_Timeline_Query.Query_Empty
      then
         return Result;
      end if;

      declare
         Count : Natural := 0;
      begin
         for Index in 1 .. Length (IDs) loop
            exit when Count >= Max;

            declare
               Item : constant Stabbypossum_JSON.Value := Get (IDs, Index);
               ID : constant String :=
                 (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                  then Top_Level (String'(Stabbypossum_JSON.Get (Item))) else "");
            begin
               Count := Count + 1;
               if ID /= "" and then not Contains_Result (ID) then
                  Append (Result, Create (ID));
               end if;
            end;
         end loop;
      end;

      return Result;
   exception
      when others =>
         return Result;
   end Timeline_Top_Level;

   function Content_Search
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Query  : String;
      Show   : Natural := 0;
      Skip   : Natural := 0) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;

      --  A search reads the newest posts and stops at whichever comes
      --  first: the matches asked for, these many posts, or this long.
      --  What lies beyond is not searched; the next page searches the
      --  same posts.
      Max_Read : constant := 5_000;
      Max_Time : constant Duration := 2.0;
      Batch    : constant := 32;

      package MD5_Sets is new Ada.Containers.Indefinite_Hashed_Sets
        (Element_Type        => String,
         Hash                => Ada.Strings.Hash,
         Equivalent_Elements => "=");

      Result  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Exact   : constant String :=
        Ada.Strings.Fixed.Trim (Query, Ada.Strings.Both);
      Started : constant Ada.Calendar.Time := Ada.Calendar.Clock;

      function Matches_Type (Value : String) return Boolean is
      begin
         return Value = "Note" or else Value = "Page"
           or else Value = "Article" or else Value = "Video"
           or else Value = "Audio" or else Value = "Event"
           or else Value = "Question";
      end Matches_Type;

      function Atto (Object : Stabbypossum_JSON.Value) return String is
         Actor : constant String := String_Field (Object, "attributedTo");
         Scheme_End : constant Natural :=
           Ada.Strings.Fixed.Index (Actor, "://");
         Host_First : constant Natural :=
           (if Scheme_End = 0 then Actor'First else Scheme_End + 3);
         Slash_Rel  : Natural;
      begin
         if Actor = "" or else Host_First > Actor'Last then
            return "";
         end if;

         Slash_Rel :=
           Ada.Strings.Fixed.Index (Actor (Host_First .. Actor'Last), "/");
         if Slash_Rel = 0 or else Slash_Rel = Actor'Last then
            return "";
         end if;

         declare
            Slash : constant Natural := Slash_Rel;
            Host  : constant String := Actor (Host_First .. Slash - 1);
            Name  : constant String := Actor (Slash + 1 .. Actor'Last);
            Last_Slash_Rel : constant Natural :=
              Ada.Strings.Fixed.Index
                (Name, "/", Ada.Strings.Backward);
         begin
            if Last_Slash_Rel = 0 then
               return "@" & Name & "@" & Host;
            else
               return "@" & Name (Last_Slash_Rel + 1 .. Name'Last)
                 & "@" & Host;
            end if;
         end;
      exception
         when others =>
            return "";
      end Atto;

      function Search_Text (Object : Stabbypossum_JSON.Value) return String is
         Text : Unbounded_String;
      begin
         if String_Field (Object, "content") /= "" then
            Append (Text, String_Field (Object, "content"));
         end if;

         if String_Field (Object, "name") /= "" then
            Append (Text, " ");
            Append (Text, String_Field (Object, "name"));
         end if;

         if Atto (Object) /= "" then
            Append (Text, " ");
            Append (Text, Atto (Object));
         end if;

         declare
            Attachments : constant Stabbypossum_JSON.Value :=
              Object_Field (Object, "attachment");
         begin
            if Stabbypossum_JSON.Kind (Attachments) = Stabbypossum_JSON.Array_Value then
               declare
                  Arr : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Attachments);
               begin
                  for Index in 1 .. Length (Arr) loop
                     declare
                        Name : constant String :=
                          String_Field (Get (Arr, Index), "name");
                     begin
                        if Name /= "" then
                           Append (Text, " ");
                           Append (Text, Name);
                        end if;
                     end;
                  end loop;
               end;
            end if;
         end;

         return Lower (Strip_HTML (To_String (Text)));
      end Search_Text;

      function Is_Blank (C : Character) return Boolean is
        (C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR);

      --  The query, lower case.  A query is words, not a pattern, so
      --  "c++" is three characters to find.  A constant: the tasks of
      --  the pool read it at once.
      Words : constant String := Lower (Exact);

      --  Every word of the query, anywhere in the text.
      function Has_Words (Object : Stabbypossum_JSON.Value) return Boolean is
         Text  : constant String := Search_Text (Object);
         First : Natural := 0;
      begin
         for Index in Words'Range loop
            if Is_Blank (Words (Index)) then
               if First /= 0 then
                  if Ada.Strings.Fixed.Index
                       (Text, Words (First .. Index - 1)) = 0
                  then
                     return False;
                  end if;
                  First := 0;
               end if;
            elsif First = 0 then
               First := Index;
            end if;
         end loop;
         return First = 0
           or else Ada.Strings.Fixed.Index
                     (Text, Words (First .. Words'Last)) /= 0;
      end Has_Words;

      Home_Complete, Federated_Complete : Boolean;
      Home : constant Stabbypossum_Local_Delivery.Live_Name_Array :=
        Stabbypossum_Local_Delivery.Live_Names
          (Stabbypossum_Local_Delivery.User_Target
             (User, Stabbypossum_Local_Delivery.Home_Timeline),
           Home_Complete);
      Federated : constant Stabbypossum_Local_Delivery.Live_Name_Array :=
        Stabbypossum_Local_Delivery.Live_Names
          (Stabbypossum_Local_Delivery.Federated_Target (Config),
           Federated_Complete);
      Next_Home      : Positive := Home'First;
      Next_Federated : Positive := Federated'First;
      Seen    : MD5_Sets.Set;
      Read    : Natural := 0;
      Found   : Natural := 0;
      Done    : Boolean := False;

      --  The next post of the two timelines, newest first, each once.
      --  From_Home says which: what reached the user's Home is theirs to
      --  search, what only reached the Federated timeline is searched as
      --  its author allows (FEP-5feb, FEP-268d).  A Federated copy whose
      --  name says it may not be found is passed over unread, and is not
      --  counted as seen, so a copy of it in Home is still found.
      function Next_MD5 (From_Home : out Boolean) return String is
      begin
         loop
            declare
               Take_Home : constant Boolean :=
                 Next_Home <= Home'Last
                 and then (Next_Federated > Federated'Last
                           or else Home (Next_Home).Arrival
                             >= Federated (Next_Federated).Arrival);
               MD5 : Unbounded_String;
            begin
               From_Home := Take_Home;
               if Take_Home then
                  MD5 := Home (Next_Home).Object_MD5;
                  Next_Home := Next_Home + 1;
               elsif Next_Federated <= Federated'Last then
                  MD5 := Federated (Next_Federated).Object_MD5;
                  Next_Federated := Next_Federated + 1;
                  if Federated (Next_Federated - 1).Search
                    = Stabbypossum_Maildir_Names.Unsearchable
                  then
                     MD5 := Null_Unbounded_String;
                  end if;
               else
                  return "";
               end if;
               if Length (MD5) > 0 and then not Seen.Contains (To_String (MD5)) then
                  Seen.Insert (To_String (MD5));
                  return Lower (To_String (MD5));
               end if;
            end;
         end loop;
      end Next_MD5;

      Public_Collection : constant String :=
        "https://www.w3.org/ns/activitystreams#Public";
      Local_Prefix : constant String := To_String (Config.Baseurl) & "/";

      --  A searchableBy (or any address list) names Who.
      function Lists (Value : Stabbypossum_JSON.Value; Who : String) return Boolean
      is
         function One (Item : Stabbypossum_JSON.Value) return Boolean is
           (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
            then String'(Stabbypossum_JSON.Get (Item)) = Who
            else String_Field (Item, "id") = Who);
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Array_Value then
            for Index in 1 .. Length (Value) loop
               if One (Get (Value, Index)) then
                  return True;
               end if;
            end loop;
            return False;
         end if;
         return One (Value);
      end Lists;

      function Names_Someone (Value : Stabbypossum_JSON.Value) return Boolean is
        (Stabbypossum_JSON.Kind (Value) in
           Stabbypossum_JSON.String_Value | Stabbypossum_JSON.Object_Value
         or else (Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Array_Value
                  and then Length (Value) > 0));

      function Author_Of (Object : Stabbypossum_JSON.Value) return String is
         Value : constant Stabbypossum_JSON.Value := Object_Field (Object, "attributedTo");
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Array_Value
           and then Length (Value) > 0
         then
            declare
               First : constant Stabbypossum_JSON.Value := Get (Value, 1);
            begin
               return (if Stabbypossum_JSON.Kind (First) = Stabbypossum_JSON.String_Value
                       then String'(Stabbypossum_JSON.Get (First))
                       else String_Field (First, "id"));
            end;
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
            return Stabbypossum_JSON.Get (Value);
         end if;
         return String_Field (Value, "id");
      end Author_Of;

      --  What a post that only reached the Federated timeline needs: its
      --  searchableBy, else its author's, naming everybody, this user, or
      --  the author's followers when the user is one; without either, the
      --  author's indexable.  The user's own posts are theirs to search.
      function Consents (Object : Stabbypossum_JSON.Value) return Boolean is
         Author : constant String := Author_Of (Object);
         Rule   : Stabbypossum_JSON.Value := Object_Field (Object, "searchableBy");
         Actor  : Stabbypossum_JSON.Value;
         Known  : Boolean := False;
         Local  : Stabbypossum_Storage.User;
      begin
         if Author = "" then
            return False;
         elsif Author = To_String (User.Actor) then
            return True;
         elsif Author'Length > Local_Prefix'Length
           and then Author (Author'First .. Author'First + Local_Prefix'Length - 1)
             = Local_Prefix
         then
            return Names_Someone (Rule)
              or else
                (Open_User
                   (Config,
                    Author (Author'First + Local_Prefix'Length .. Author'Last),
                    Local)
                 and then Local.Indexable);
         end if;
         Known := Get_Object (Config, Author, Actor);
         if not Names_Someone (Rule) and then Known then
            Rule := Object_Field (Actor, "searchableBy");
         end if;
         if Names_Someone (Rule) then
            return Lists (Rule, Public_Collection)
              or else Lists (Rule, "as:Public")
              or else Lists (Rule, "Public")
              or else Lists (Rule, To_String (User.Actor))
              or else
                (Known
                 and then String_Field (Actor, "followers") /= ""
                 and then Lists (Rule, String_Field (Actor, "followers"))
                 and then Is_Following (User, Author));
         end if;
         return Known and then Boolean_Field (Actor, "indexable");
      exception
         when others =>
            return False;
      end Consents;
   begin
      if Exact = "" then
         return Result;
      end if;

      while not Done loop
         declare
            MD5s    : array (1 .. Batch) of Unbounded_String;
            Homes   : array (1 .. Batch) of Boolean := [others => False];
            Matched : array (1 .. Batch) of Boolean := [others => False];
            Count   : Natural := 0;

            --  One slot each, from any task of the pool.
            procedure Look (Index : Positive) is
               Object : Stabbypossum_JSON.Value;
            begin
               if Get_Object_By_MD5 (Config, To_String (MD5s (Index)), Object)
                 and then Matches_Type (String_Field (Object, "type", "-"))
               then
                  declare
                     ID : constant String := String_Field (Object, "id");
                  begin
                     Matched (Index) :=
                       ID /= ""
                       and then not Is_Hidden (User, ID)
                       and then (Homes (Index) or else Consents (Object))
                       and then (ID = Exact
                                 or else String_Field (Object, "url") = Exact
                                 or else Has_Words (Object));
                  end;
               end if;
            exception
               when others =>
                  Matched (Index) := False;
            end Look;
         begin
            while Count < Batch
              and then Read + Count < Max_Read
            loop
               declare
                  From_Home : Boolean;
                  MD5 : constant String := Next_MD5 (From_Home);
               begin
                  exit when MD5 = "";
                  Count := Count + 1;
                  MD5s (Count) := To_Unbounded_String (MD5);
                  Homes (Count) := From_Home;
               end;
            end loop;
            exit when Count = 0;

            Stabbypossum_Fetch_Pool.Run_All (Count, Look'Access);
            Read := Read + Count;

            for Index in 1 .. Count loop
               if Matched (Index) then
                  Found := Found + 1;
                  if Found > Skip then
                     Append (Result, Create (To_String (MD5s (Index))));
                     if Show /= 0 and then Length (Result) >= Show then
                        Done := True;
                        exit;
                     end if;
                  end if;
               end if;
            end loop;

            Done := Done
              or else Read >= Max_Read
              or else Ada.Calendar.Clock - Started >= Max_Time;
         end;
      end loop;

      return Result;
   exception
      when others =>
         return Result;
   end Content_Search;

   function Top_Ten
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Count  : Natural := 10) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;

      type Top_Item is record
         ID        : Unbounded_String;
         Likes     : Natural := 0;
         Announces : Natural := 0;
         Reactions : Natural := 0;
      end record;

      package Entry_Vectors is new Ada.Containers.Vectors
        (Positive, Top_Item);

      Entries : Entry_Vectors.Vector;
      Result  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;

      function Index_Len (Path : String) return Natural is
         Lines : constant Line_Vectors.Vector := Read_Text_Lines (Path);
      begin
         return Natural (Lines.Length);
      exception
         when others =>
            return 0;
      end Index_Len;

      function Is_Message_Mine (ID : String) return Boolean is
         Actor : constant String := To_String (User.Actor) & "/";
      begin
         return ID'Length > Actor'Length
           and then ID (ID'First .. ID'First + Actor'Length - 1) = Actor;
      end Is_Message_Mine;

      function Already_Seen (ID : String) return Boolean is
      begin
         for Item of Entries loop
            if To_String (Item.ID) = ID then
               return True;
            end if;
         end loop;

         return False;
      end Already_Seen;

      procedure Add_Entry (ID : String) is
         Path : constant String := Object_Path (Config, ID);
         Stem : constant String := Path (Path'First .. Path'Last - 5);
      begin
         Entries.Append
           (Top_Item'
              (To_Unbounded_String (ID),
               Index_Len (Stem & "_l.idx"),
               Index_Len (Stem & "_a.idx"),
               Index_Len (Stem & "_e.idx")));
      end Add_Entry;

      function Score (Item : Top_Item) return Natural is
      begin
         return Item.Likes + Item.Announces + Item.Reactions;
      end Score;

      procedure Append_Result (Item : Top_Item) is
         Row : Stabbypossum_JSON.Value := Create_Array;
      begin
         Append (Row, Create (To_String (Item.ID)));
         Append (Row, Create (Interfaces.Integer_64 (Item.Likes)));
         Append (Row, Create (Interfaces.Integer_64 (Item.Announces)));
         Append (Row, Create (Interfaces.Integer_64 (Item.Reactions)));
         Append (Result, Row);
      end Append_Result;

      IDs : Stabbypossum_JSON.Value;
      More : Boolean;
      Query : Stabbypossum_Local_Timeline_Query.Query_Status;
   begin
      Stabbypossum_Local_Timeline_Query.Read_URIs
        (Target    => Stabbypossum_Local_Delivery.User_Target
           (User, Stabbypossum_Local_Delivery.Authored_Timeline),
         Max_Items => Stabbypossum_Local_Timeline_Query.Max_Query_Items,
         URIs      => IDs,
         Has_More  => More,
         Status    => Query);
      if Query not in Stabbypossum_Local_Timeline_Query.Query_Read
        | Stabbypossum_Local_Timeline_Query.Query_Empty
      then
         return Result;
      end if;

      for Cursor in 1 .. Length (IDs) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (IDs, Cursor);
            Ref : constant String :=
              (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
               then String'(Stabbypossum_JSON.Get (Item)) else "");
            Object : Stabbypossum_JSON.Value;
            ID : Unbounded_String;
         begin
            if Ref /= ""
              and then Get_Object (Config, Ref, Object)
            then
               ID := To_Unbounded_String (String_Field (Object, "id", "-"));

               if Is_Message_Mine (To_String (ID))
                 and then not Already_Seen (To_String (ID))
               then
                  Add_Entry (To_String (ID));
               end if;
            end if;
         end;
      end loop;

      while not Entries.Is_Empty loop
         exit when Count /= 0 and then Length (Result) >= Count;

         declare
            Best : Positive := 1;
            Best_Score : Natural := Score (Entries.Element (1));
         begin
            for Index in 2 .. Natural (Entries.Length) loop
               if Score (Entries.Element (Index)) > Best_Score then
                  Best := Index;
                  Best_Score := Score (Entries.Element (Index));
               end if;
            end loop;

            Append_Result (Entries.Element (Best));
            Entries.Delete (Best);
         end;
      end loop;

      return Result;
   exception
      when others =>
         return Result;
   end Top_Ten;

   function Export_Posts
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean
   is
      use Stabbypossum_JSON;

      Public_Address : constant String :=
        "https://www.w3.org/ns/activitystreams#Public";
      Output_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (User.Basedir), "export"),
           "outbox.json");
      Result : Stabbypossum_JSON.Value := Create_Object;
      Items  : Stabbypossum_JSON.Value := Create_Array;
      Count  : Natural := 0;
      IDs : Stabbypossum_JSON.Value;
      More : Boolean;
      Query : Stabbypossum_Local_Timeline_Query.Query_Status;

      function Attributed_To (Object : Stabbypossum_JSON.Value) return String is
      begin
         if String_Field (Object, "attributedTo") /= "" then
            return String_Field (Object, "attributedTo");
         end if;

         return String_Field (Object, "actor");
      end Attributed_To;

      function Msg_Create (Object : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value is
         Obj_ID : constant String := String_Field (Object, "id");
         Published : constant String := String_Field (Object, "published");
         Atto : constant String := Attributed_To (Object);
         Msg : Stabbypossum_JSON.Value := Create_Object;
      begin
         Msg := Stabbypossum_JSON.With_Field (Msg, "@context", Stabbypossum_JSON.Create
           ("https://www.w3.org/ns/activitystreams"));
         Msg := Stabbypossum_JSON.With_Field (Msg, "type", Stabbypossum_JSON.Create ("Create"));
         Stabbypossum_JSON.Set_Field (Msg, "id", Obj_ID & "/Create");
         Stabbypossum_JSON.Set_Field (Msg, "actor", To_String (User.Actor));

         if Published /= "" then
            Stabbypossum_JSON.Set_Field (Msg, "published", Published);
         end if;

         if Atto /= "" then
            Stabbypossum_JSON.Set_Field (Msg, "attributedTo", Atto);
         end if;

         if Stabbypossum_JSON.Kind (Object_Field (Object, "cc")) /= Stabbypossum_JSON.Null_Value then
            Stabbypossum_JSON.Set_Field (Msg, "cc", Object_Field (Object, "cc"));
         end if;

         if Stabbypossum_JSON.Kind (Object_Field (Object, "to")) /= Stabbypossum_JSON.Null_Value then
            Stabbypossum_JSON.Set_Field (Msg, "to", Object_Field (Object, "to"));
         else
            Stabbypossum_JSON.Set_Field (Msg, "to", Public_Address);
         end if;

         Stabbypossum_JSON.Set_Field (Msg, "object", Object);
         return Msg;
      end Msg_Create;
   begin
      Stabbypossum_Local_Timeline_Query.Read_URIs
        (Target    => Stabbypossum_Local_Delivery.User_Target
           (User, Stabbypossum_Local_Delivery.Authored_Timeline),
         Max_Items => Stabbypossum_Local_Timeline_Query.Max_Query_Items,
         URIs      => IDs,
         Has_More  => More,
         Status    => Query);
      if Query not in Stabbypossum_Local_Timeline_Query.Query_Read
        | Stabbypossum_Local_Timeline_Query.Query_Empty
        or else More
      then
         return False;
      end if;

      if Length (IDs) > 0 then
         for Cursor in 1 .. Length (IDs) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Get (IDs, Cursor);
               Ref : constant String :=
                 (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                  then String'(Stabbypossum_JSON.Get (Item)) else "");
               Object : Stabbypossum_JSON.Value;
            begin
               if Ref /= ""
                 and then Get_Object (Config, Ref, Object)
                 and then String_Field (Object, "type") = "Note"
                 and then Attributed_To (Object) = To_String (User.Actor)
                 and then Is_Public_To (Object)
               then
                  Append (Items, Msg_Create (Object));
                  Count := Count + 1;
               end if;
            end;
         end loop;
      end if;

      Result := Stabbypossum_JSON.With_Field (Result, "@context", Stabbypossum_JSON.Create
        ("https://www.w3.org/ns/activitystreams"));
      Result := Stabbypossum_JSON.With_Field (Result, "id", Stabbypossum_JSON.Create ("outbox.json"));
      Result := Stabbypossum_JSON.With_Field (Result, "type", Stabbypossum_JSON.Create ("OrderedCollection"));
      Stabbypossum_JSON.Set_Field (Result, "orderedItems", Items);
      Stabbypossum_JSON.Set_Field (Result, "totalItems", Integer (Count));

      return Write_Text_File
        (Output_Path, Write (Result));
   exception
      when others =>
         return False;
   end Export_Posts;

   function Export_CSV
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean
   is
      use Stabbypossum_JSON;

      Export_Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "export");

      function Fake_Webfinger_User (Actor : String) return String is
         Scheme_End : Natural := 0;
         Host_First : Natural := Actor'First;
         Host_Last  : Natural := 0;
         User_First : Natural := 0;
      begin
         if Actor'Length < 8 then
            return "";
         end if;

         if Actor'Length >= 8
           and then Actor (Actor'First .. Actor'First + 7) = "https://"
         then
            Scheme_End := Actor'First + 7;
         elsif Actor'Length >= 7
           and then Actor (Actor'First .. Actor'First + 6) = "http://"
         then
            Scheme_End := Actor'First + 6;
         else
            return "";
         end if;

         Host_First := Scheme_End + 1;

         for Index in Host_First .. Actor'Last loop
            if Actor (Index) = '/' then
               Host_Last := Index - 1;
               exit;
            end if;
         end loop;

         if Host_Last = 0 or else Host_Last < Host_First then
            return "";
         end if;

         for Index in reverse Host_Last + 2 .. Actor'Last loop
            if Actor (Index) = '/' then
               User_First := Index + 1;
               exit;
            end if;
         end loop;

         if User_First = 0 or else User_First > Actor'Last then
            return "";
         end if;

         return Actor (User_First .. Actor'Last)
           & "@"
           & Actor (Host_First .. Host_Last);
      end Fake_Webfinger_User;

      function Read_Indexed_Object
        (Ref    : String;
         Object : out Stabbypossum_JSON.Value) return Boolean
      is
      begin
         if Is_Hex_String (Ref) then
            return Get_Object_By_MD5 (Config, Lower (Ref), Object);
         else
            return Get_Object (Config, Ref, Object);
         end if;
      end Read_Indexed_Object;

      function Write_Export_File
        (Path : String;
         Text : String) return Boolean
      is
         Root : constant String := Ada.Directories.Containing_Directory (Path);
      begin
         return Stabbypossum_FS.Write_Exact_Text_File_Under
           (Root, Path, Text, Overwrite => True);
      end Write_Export_File;

      function Export_Bookmarks return Boolean is
         Index_Path : constant String :=
           Ada.Directories.Compose (To_String (User.Basedir), "bookmark.idx");
         Output_Path : constant String :=
           Ada.Directories.Compose (Export_Dir, "bookmarks.csv");
         Lines  : constant Line_Vectors.Vector := Read_Text_Lines (Index_Path);
         Output : Unbounded_String;
         Object : Stabbypossum_JSON.Value;
      begin
         if not Lines.Is_Empty then
            for Cursor in Lines.First_Index .. Lines.Last_Index loop
               declare
                  Ref : constant String := To_String (Lines.Element (Cursor));
               begin
                  if Ref /= ""
                    and then Read_Indexed_Object (Ref, Object)
                    and then String_Field (Object, "id") /= ""
                  then
                     Append (Output, String_Field (Object, "id"));
                     Append (Output, ASCII.LF);
                  end if;
               end;
            end loop;
         end if;

         return Write_Export_File (Output_Path, To_String (Output));
      exception
         when others =>
            return False;
      end Export_Bookmarks;

      function Export_Lists return Boolean is
         Output_Path : constant String :=
           Ada.Directories.Compose (Export_Dir, "lists.csv");
         Output : Unbounded_String;
         List_Items : constant Stabbypossum_JSON.Value := Lists (User);
      begin
         for List_Index in 1 .. Length (List_Items) loop
            declare
               Item    : constant Stabbypossum_JSON.Value := Get (List_Items, List_Index);
               List_ID : constant String := String_Field (Item, "id");
               Title   : constant String := String_Field (Item, "name");
               Members : constant Stabbypossum_JSON.Value := List_Members (User, List_ID);
            begin
               for Member_Index in 1 .. Length (Members) loop
                  declare
                     Actor_Object : Stabbypossum_JSON.Value;
                     Member       : constant Stabbypossum_JSON.Value :=
                       Get (Members, Member_Index);
                  begin
                     if Stabbypossum_JSON.Kind (Member) = Stabbypossum_JSON.String_Value
                       and then Get_Object_By_MD5
                         (Config, String'(Stabbypossum_JSON.Get (Member)), Actor_Object)
                     then
                        declare
                           UID : constant String :=
                             Fake_Webfinger_User
                               (String_Field (Actor_Object, "id"));
                        begin
                           if UID /= "" then
                              Append (Output, Title);
                              Append (Output, ",");
                              Append (Output, UID);
                              Append (Output, ASCII.LF);
                           end if;
                        end;
                     end if;
                  end;
               end loop;
            end;
         end loop;

         return Write_Export_File (Output_Path, To_String (Output));
      exception
         when others =>
            return False;
      end Export_Lists;

   begin
      Stabbypossum_FS.Create_Path (Export_Dir);

      return Export_Bookmarks
        and then Export_Lists;
   exception
      when others =>
         return False;
   end Export_CSV;

   function Admire_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Actor  : String;
      Like   : Boolean) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
      Suffix : constant String := (if Like then "_l.idx" else "_a.idx");
   begin
      return Append_Index
        (Path (Path'First .. Path'Last - 5) & Suffix, Actor);
   end Admire_Object;

   function Timeline_Admire_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Actor  : String;
      Like   : Boolean) return Boolean
   is
      function Ensure_User_Cache (Cache : String) return Boolean is
      begin
         return Stabbypossum_FS.Exists (Cache_Path (User, Cache, ID))
           or else User_Cache_Add (Config, User, ID, Cache);
      end Ensure_User_Cache;
   begin
      if Actor = To_String (User.Actor) then
         if not Like
           and then
             (not Ensure_User_Cache ("public")
              or else not Ensure_User_Cache ("private"))
         then
            return False;
         end if;

         if not Ensure_User_Cache ("admire") then
            return False;
         end if;
      end if;

      return Admire_Object (Config, ID, Actor, Like);
   end Timeline_Admire_Object;

   function Unadmire_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Actor  : String;
      Like   : Boolean) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
      Suffix : constant String := (if Like then "_l.idx" else "_a.idx");
   begin
      return Delete_Index
        (Path (Path'First .. Path'Last - 5) & Suffix, Actor);
   end Unadmire_Object;

   function Delete_User_Admire
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return User_Cache_Del (User, ID, "admire");
   end Delete_User_Admire;

   function Timeline_Emoji_React
     (Config   : Stabbypossum_Server_Config.Server_Config;
      User     : Stabbypossum_Storage.User;
      ID       : String;
      Reaction : Stabbypossum_JSON.Value) return Boolean
   is
      Admire_Path : constant String := Cache_Path (User, "admire", ID);
   begin
      if not Stabbypossum_FS.Exists (Admire_Path)
        and then not User_Cache_Add (Config, User, ID, "admire")
      then
         return False;
      end if;

      return Add_Emoji_React (Config, ID, Reaction);
   end Timeline_Emoji_React;

   function Add_Emoji_React
     (Config   : Stabbypossum_Server_Config.Server_Config;
      ID       : String;
      Reaction : Stabbypossum_JSON.Value) return Boolean
   is
      Reaction_ID : constant String := String_Field (Reaction, "id");
      Path        : constant String := Object_Path (Config, ID);
   begin
      if Reaction_ID = "" then
         return False;
      end if;

      --  A reaction delivered twice is taken once: the second copy finds
      --  the first stored and is done, not refused until it runs out.
      return (Object_Exists (Config, Reaction_ID)
              or else Add_Object (Config, Reaction_ID, Reaction))
        and then Append_Index
          (Path (Path'First .. Path'Last - 5) & "_e.idx", Reaction_ID);
   end Add_Emoji_React;

   function Delete_Emoji_React
     (Config      : Stabbypossum_Server_Config.Server_Config;
      ID          : String;
      Reaction_ID : String) return Boolean
   is
      Path : constant String := Object_Path (Config, ID);
   begin
      if Reaction_ID = "" then
         return False;
      end if;

      return Delete_Index
        (Path (Path'First .. Path'Last - 5) & "_e.idx", Reaction_ID)
        and then Delete_Object (Config, Reaction_ID);
   end Delete_Emoji_React;

   function Archive_Ignored
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
      Ntid : constant String := Queue_Id_For_Retry (0);
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (Config.Basedir), "ignored"),
           Ntid & ".json");
   begin
      return Write_JSON_File (Path, Message);
   end Archive_Ignored;

   function Notification_Dedup_Path
     (User      : Stabbypossum_Storage.User;
      Type_Name : String;
      Objid     : String) return String
   is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest (Type_Name & ASCII.NUL & Objid);
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (User.Basedir), "notify"),
         ".seen-" & String (Digest));
   end Notification_Dedup_Path;

   function Notification_Message_Projection
     (Message : Stabbypossum_JSON.Value)
      return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Result : Stabbypossum_JSON.Value := Create_Object;
      Type_Name : constant String := String_Field (Message, "type");
      Message_ID : constant String := String_Field (Message, "id");
      Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
      In_Reply_To : constant String := String_Field (Object, "inReplyTo");
   begin
      if Type_Name /= "" then
         Stabbypossum_JSON.Set_Field (Result, "type", Type_Name);
      end if;
      if Message_ID /= "" then
         Stabbypossum_JSON.Set_Field (Result, "id", Message_ID);
      end if;

      if In_Reply_To /= "" then
         declare
            Object_Result : Stabbypossum_JSON.Value := Create_Object;
         begin
            Stabbypossum_JSON.Set_Field (Object_Result, "inReplyTo", In_Reply_To);
            Stabbypossum_JSON.Set_Field (Result, "object", Object_Result);
         end;
      end if;

      if Stabbypossum_JSON.Kind (Message) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field
        (Message, "tag")
      then
         declare
            Tags : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Message, "tag");
         begin
            if Stabbypossum_JSON.Kind (Tags) = Stabbypossum_JSON.Array_Value then
               declare
                  Source : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Tags);
               begin
                  if Length (Source) > 0 then
                     declare
                        Tag : constant Stabbypossum_JSON.Value := Get (Source, 1);
                        Tag_Result : Stabbypossum_JSON.Value := Create_Object;
                        Icon : constant Stabbypossum_JSON.Value := Object_Field (Tag, "icon");
                        Icon_Result : Stabbypossum_JSON.Value := Create_Object;
                        Result_Tags : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
                        Tag_Type : constant String := String_Field (Tag, "type");
                        Tag_Name : constant String := String_Field (Tag, "name");
                        Icon_URL : constant String := String_Field (Icon, "url");
                     begin
                        if Tag_Type /= "" then
                           Stabbypossum_JSON.Set_Field (Tag_Result, "type", Tag_Type);
                        end if;
                        if Tag_Name /= "" then
                           Stabbypossum_JSON.Set_Field (Tag_Result, "name", Tag_Name);
                        end if;
                        if Icon_URL /= "" then
                           Stabbypossum_JSON.Set_Field (Icon_Result, "url", Icon_URL);
                           Stabbypossum_JSON.Set_Field (Tag_Result, "icon", Icon_Result);
                        end if;
                        Append (Result_Tags, Tag_Result);
                        Stabbypossum_JSON.Set_Field (Result, "tag", Result_Tags);
                     end;
                  end if;
               end;
            end if;
         end;
      end if;

      return Result;
   end Notification_Message_Projection;

   type Notification_Write_Status is
     (Notification_Written, Notification_Too_Large, Notification_Write_Failed);

   function Write_Notification
     (Path  : String;
      Value : Stabbypossum_JSON.Value) return Notification_Write_Status
   is
      Text : constant String :=
        Stabbypossum_JSON.Write (Value) & ASCII.LF;
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      if not Stabbypossum_Payload_Limits_Helpers.Within_Limit
        (Stabbypossum_Payload_Limits_Helpers.Notification_Record, Text'Length)
      then
         return Notification_Too_Large;
      end if;

      if Stabbypossum_FS.Write_Text_File_Under
        (Root, Path, Text, Overwrite => False)
      then
         return Notification_Written;
      end if;

      return Notification_Write_Failed;
   end Write_Notification;

   function Mark_Notification_Seen
     (User      : Stabbypossum_Storage.User;
      Type_Name : String;
      Objid     : String;
      Ntid      : String) return Boolean
   is
      Marker : constant String :=
        Notification_Dedup_Path (User, Type_Name, Objid);
      Root : constant String := Ada.Directories.Containing_Directory (Marker);
   begin
      if Objid = "" or else Stabbypossum_FS.Exists_Under (Root, Marker) then
         return True;
      end if;

      return Stabbypossum_FS.Write_Exact_Text_File_Under
        (Root, Marker, Ntid & ASCII.LF, Overwrite => False)
        or else Stabbypossum_FS.Exists_Under (Root, Marker);
   end Mark_Notification_Seen;

   function Notify_Exists
     (User      : Stabbypossum_Storage.User;
      Type_Name : String;
      Objid     : String) return Boolean
   is
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "notify");
      Marker : constant String :=
        Notification_Dedup_Path (User, Type_Name, Objid);
   begin
      if Objid = "" or else not Stabbypossum_FS.Exists (Dir) then
         return False;
      end if;

      return Stabbypossum_FS.Exists_Under (Dir, Marker);
   exception
      when others =>
         return False;
   end Notify_Exists;

   function Notify_Add
     (User      : Stabbypossum_Storage.User;
      Type_Name : String;
      Utype     : String;
      Actor     : String;
      Objid     : String;
      Message   : Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Ntid : constant String := Queue_Id_For_Retry (0);
      Dir  : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "notify");
      Path : constant String := Ada.Directories.Compose (Dir, Ntid & ".json");
      Noti : Stabbypossum_JSON.Value := Create_Object;
      Write_Status : Notification_Write_Status;
   begin
      -- Federated delivery is not guaranteed exactly-once: a remote
      -- server retrying a Create/Like/Announce/etc. (or delivering to
      -- both a direct and shared inbox) would otherwise produce a fresh
      -- notify file per attempt, since nothing else here is keyed by the
      -- underlying activity/object. That showed up live as replies
      -- appearing tripled on notification-driven clients (Tusky,
      -- Pinafore) while the thread view (deduplicated by status id)
      -- looked normal.
      if Notify_Exists (User, Type_Name, Objid) then
         return True;
      end if;

      Stabbypossum_JSON.Set_Field (Noti, "id", Ntid);
      Stabbypossum_JSON.Set_Field (Noti, "type", Type_Name);
      Stabbypossum_JSON.Set_Field (Noti, "utype", Utype);
      Stabbypossum_JSON.Set_Field (Noti, "actor", Actor);
      Stabbypossum_JSON.Set_Field (Noti, "date", ISO_UTC_Now);
      Stabbypossum_JSON.Set_Field (Noti, "msg", Notification_Message_Projection (Message));

      if Objid /= "" then
         Stabbypossum_JSON.Set_Field (Noti, "objid", Objid);
      end if;

      Write_Status := Write_Notification (Path, Noti);
      if Write_Status = Notification_Write_Failed then
         return False;
      elsif Write_Status = Notification_Too_Large then
         Stabbypossum_Log.Error_XULF
           (Context => "storage.notification",
            Event   => "record-rejected",
            Reason  => "oversized-notification-record",
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 4910,
            Site    => "xulf-dd63874f-cc02-4e45-88ce-a22d10be397f",
            Extra   =>
              Stabbypossum_Log.Field ("action", "notify-add")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("notification-type", Type_Name)
              & Stabbypossum_Log.Field ("object-id", Objid)
              & Stabbypossum_Log.Field
                ("maximum-bytes",
                 Stabbypossum_Payload_Limits_Helpers
                   .Max_Notification_Record_Bytes)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,notification-type,object-id,maximum-bytes,retry");
         declare
            Marker_Written : constant Boolean :=
              Mark_Notification_Seen (User, Type_Name, Objid, Ntid);
            pragma Unreferenced (Marker_Written);
         begin
            --  An abusive notification must not keep its parent spool job
            --  alive forever merely because even the compact projection is
            --  too large.  The underlying accepted object remains stored.
            return True;
         end;
      end if;

      return Mark_Notification_Seen (User, Type_Name, Objid, Ntid);
   end Notify_Add;

   function Spool_Base (User : Stabbypossum_Storage.User) return String is
      User_Root : constant String :=
        Ada.Directories.Containing_Directory (To_String (User.Basedir));
   begin
      return Ada.Directories.Containing_Directory (User_Root);
   end Spool_Base;

   function Stable_Notification_ID
     (Domain   : String;
      UID      : String;
      Type_Name : String;
      Actor    : String;
      Objid    : String) return String
   is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          (Domain & ASCII.NUL & UID & ASCII.NUL & Type_Name & ASCII.NUL
           & Actor & ASCII.NUL & Objid);
   begin
      return String (Digest);
   end Stable_Notification_ID;

   function Stable_Notification_Record_ID (Event_ID : String) return String is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("notification-record" & ASCII.NUL & Event_ID);
   begin
      return String (Digest);
   end Stable_Notification_Record_ID;

   function Enqueue_Notify_Webhook
     (User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value;
      Retries : Natural := 0;
      Retry_Minutes : Natural := 0;
      Event_ID : String := "") return Boolean
   is
      pragma Unreferenced (Retries, Retry_Minutes);
   begin
      return Stabbypossum_Queue_Publisher.Publish_Notify_Webhook
        (Spool_Base (User), To_String (User.UID), Message, Event_ID);
   end Enqueue_Notify_Webhook;

   function Notify_Add_With_Webhook
     (Config    : Stabbypossum_Server_Config.Server_Config;
      User      : Stabbypossum_Storage.User;
      Type_Name : String;
      Utype     : String;
      Actor     : String;
      Objid     : String;
      Message   : Stabbypossum_JSON.Value;
      Persist   : Boolean := True;
      Event_ID  : String := "";
      Event_Date : String := "") return Boolean
   is
      use Stabbypossum_JSON;
      Stable_Event_ID : constant String :=
        (if Event_ID /= "" then Event_ID
         elsif not Persist and then Objid /= "" then
           Stable_Notification_ID
             ("notification", To_String (User.UID), Type_Name, Actor, Objid)
         else "");
      Ntid : constant String :=
        (if Stable_Event_ID = "" then Queue_Id_For_Retry (0)
         else Stable_Notification_Record_ID (Stable_Event_ID));
      Dir  : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "notify");
      Path : constant String := Ada.Directories.Compose (Dir, Ntid & ".json");
      Noti : Stabbypossum_JSON.Value := Create_Object;
      Write_Status : Notification_Write_Status;
      Webhook : constant String :=
        String_Field (User_Config (User), "notify_webhook");
      Email : constant String :=
        String_Field (User_Config (User), "email");
      Ntfy_Server : constant String :=
        String_Field (User_Config (User), "ntfy_server");
      Ntfy_Token : constant String :=
        String_Field (User_Config (User), "ntfy_token");
      Notify_Body : constant String :=
        "User  : @"
        & To_String (User.UID)
        & "@"
        & To_String (Config.Host)
        & ASCII.LF
        & (if Utype /= "(null)"
           then "Type  : " & Type_Name & " + " & Utype & ASCII.LF
           else "Type  : " & Type_Name & ASCII.LF)
        & "Actor : "
        & Actor
        & ASCII.LF
        & (if Objid /= ""
           then "Object: " & Objid & ASCII.LF
           else "");
   begin
      --  The legacy record path retains its historical seen marker.  After
      --  ACTIVE, callers pass the durable parent Event_ID instead: each
      --  external side-effect publisher derives a channel-separated logical
      --  ID from it, without writing notify.idx or the legacy seen marker.
      if Persist and then Notify_Exists (User, Type_Name, Objid) then
         return True;
      end if;

      Stabbypossum_JSON.Set_Field (Noti, "id", Ntid);
      Stabbypossum_JSON.Set_Field (Noti, "type", Type_Name);
      Stabbypossum_JSON.Set_Field (Noti, "utype", Utype);
      Stabbypossum_JSON.Set_Field (Noti, "actor", Actor);
      Stabbypossum_JSON.Set_Field (Noti, "date", (if Event_Date /= "" then Event_Date else ISO_UTC_Now));
      Stabbypossum_JSON.Set_Field (Noti, "msg", Notification_Message_Projection (Message));

      if Objid /= "" then
         Stabbypossum_JSON.Set_Field (Noti, "objid", Objid);
      end if;

      if Persist then
         Write_Status := Write_Notification (Path, Noti);
         if Write_Status = Notification_Write_Failed then
            return False;
         elsif Write_Status = Notification_Too_Large then
            Stabbypossum_Log.Error_XULF
              (Context => "storage.notification",
               Event   => "record-rejected",
               Reason  => "oversized-notification-record",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 5037,
               Site    => "xulf-b0bf2d82-f5fe-4380-94e7-9e04ca02e6f1",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "notify-add-with-webhook")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("notification-type", Type_Name)
                 & Stabbypossum_Log.Field ("object-id", Objid)
                 & Stabbypossum_Log.Field
                   ("maximum-bytes",
                    Stabbypossum_Payload_Limits_Helpers
                      .Max_Notification_Record_Bytes)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uid,notification-type,object-id,maximum-bytes,retry");
            declare
               Marker_Written : constant Boolean :=
                 Mark_Notification_Seen (User, Type_Name, Objid, Ntid);
               pragma Unreferenced (Marker_Written);
            begin
               return True;
            end;
         end if;

         if not Mark_Notification_Seen (User, Type_Name, Objid, Ntid) then
            return False;
         end if;
      end if;

      if not Config.Disable_Notify_Webhook
        and then (Webhook'Length >= 7)
        and then
          (Webhook (Webhook'First .. Webhook'First + 6) = "http://"
           or else
             (Webhook'Length >= 8
              and then Webhook (Webhook'First .. Webhook'First + 7)
                = "https://"))
      then
         declare
            Msg : Stabbypossum_JSON.Value := Noti;
            Actor_Object : Stabbypossum_JSON.Value;
            Reply_Object : Stabbypossum_JSON.Value;
            In_Reply_To : constant String :=
              String_Field (Object_Field (Message, "object"), "inReplyTo");
         begin
            --  Keep the historical webhook payload rich.  Only the durable
            --  notification record is projected; this in-memory copy is
            --  handed directly to the bounded durable spool.
            Stabbypossum_JSON.Set_Field (Msg, "msg", Message);
            Stabbypossum_JSON.Set_Field (Msg, "target", To_String (User.Actor));
            Stabbypossum_JSON.Set_Field (Msg, "uid", To_String (User.UID));
            Stabbypossum_JSON.Set_Field (Msg, "basedir", To_String (Config.Basedir));
            Stabbypossum_JSON.Set_Field (Msg, "baseurl", To_String (Config.Baseurl));

            if Get_Object (Config, Actor, Actor_Object) then
               Stabbypossum_JSON.Set_Field (Msg, "account", Actor_Object);
            end if;

            if In_Reply_To /= ""
              and then Get_Object (Config, In_Reply_To, Reply_Object)
            then
               Stabbypossum_JSON.Set_Field (Msg, "reply", Reply_Object);
            end if;

            if not Enqueue_Notify_Webhook
              (User, Msg, Event_ID => Stable_Event_ID)
            then
               return False;
            end if;
         end;
      end if;

      if Stabbypossum_Email_Delivery.Enabled (Config)
        and then Email /= ""
        and then Email (Email'First) /= '['
      then
         declare
            Profile : constant Stabbypossum_Server_Config.Public_Profile :=
              Stabbypossum_Server_Config.Load_Public_Profile (Config);
            Mailbox : constant String :=
              To_String (Profile.Mail_From_Address);
            Domain  : constant String :=
              To_String (Profile.Mail_From_Domain);
            --  A mailbox written in full is taken whole; otherwise the
            --  domain is added.  Whoever fills the form should not have
            --  to know which half we wanted.
            Address : constant String :=
              (if (for some C of Mailbox => C = '@') then Mailbox
               elsif Domain = "" then Mailbox
               else Mailbox & "@" & Domain);
            Display : constant String := To_String (Profile.Mail_From_Name);
            From : constant String := "<" & Address & ">";
            Subject : constant String :=
              "Notification for @"
              & To_String (User.UID)
              & "@"
              & To_String (Config.Host);
            Header : constant String :=
              "From: "
              --  Quoted unless plainly safe.  A comma in a display name
              --  reads as a second address, and the message is refused
              --  after the body has already been sent.
              & (if Display = "" then ""
                 else Stabbypossum_Mail_From_Helpers.Quoted_Display (Display)
                   & " ")
              & From
              & ASCII.LF
              & "To: "
              & Email
              & ASCII.LF
              & "Subject: "
              & Subject
              & ASCII.LF
              & ASCII.LF;
            Mailinfo : Stabbypossum_JSON.Value := Create_Object;
         begin
            Stabbypossum_JSON.Set_Field (Mailinfo, "from", From);
            Stabbypossum_JSON.Set_Field (Mailinfo, "to", Email);
            Stabbypossum_JSON.Set_Field (Mailinfo, "body", Header & Notify_Body);

            if not Enqueue_Email
              (Config, Mailinfo, Event_ID => Stable_Event_ID)
            then
               return False;
            end if;
         end;
      end if;

      if Ntfy_Server /= "" then
         if not Enqueue_Ntfy
           (Config, User, Notify_Body, Ntfy_Server, Ntfy_Token,
            Event_ID => Stable_Event_ID)
         then
            return False;
         end if;
      end if;

      return True;
   end Notify_Add_With_Webhook;

   function Hostname_From_URL (URL : String) return String is
      Work_Start : Natural := URL'First;
      Slash      : Natural;
      Host_End   : Natural;
   begin
      if URL'Length = 0 then
         return "";
      end if;

      if URL'Length >= 7
        and then URL (URL'First .. URL'First + 6) = "http://"
      then
         Work_Start := URL'First + 7;
      elsif URL'Length >= 8
        and then URL (URL'First .. URL'First + 7) = "https://"
      then
         Work_Start := URL'First + 8;
      end if;

      Slash := Ada.Strings.Fixed.Index (URL (Work_Start .. URL'Last), "/");
      if Slash = 0 then
         Host_End := URL'Last;
      else
         Host_End := Slash - 1;
      end if;

      if Host_End < Work_Start then
         return "";
      end if;

      -- Normalize (lowercase, strip trailing '.', strip port) so every
      -- block-list write and lookup uses one consistent key, closing a
      -- bypass where "EVIL.example"/"evil.example."/"evil.example:443"
      -- were each treated as a different, unblocked host.
      if Host_End - Work_Start + 1 > Stabbypossum_URL_Helpers.Max_URL_Length then
         return "";
      end if;

      return Stabbypossum_URL_Helpers.Normalize_Host
        (URL (Work_Start .. Host_End));
   end Hostname_From_URL;

   function Instance_Hostname (URL : String) return String is
   begin
      return Hostname_From_URL (URL);
   end Instance_Hostname;

   function Instance_Apply_Probe_Report
     (Config      : Stabbypossum_Server_Config.Server_Config;
      Remote_Host : String;
      Software    : String;
      Report      : Stabbypossum_Instance_Policy_Helpers.Probe_Report)
      return Integer
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Base        => To_String (Config.Basedir),
         Remote_Host => Remote_Host,
         Software    => Software,
         Report      => Report);
   end Instance_Apply_Probe_Report;

   function Instance_Policy_Delivery_Record
     (Config     : Stabbypossum_Server_Config.Server_Config;
      URL        : String;
      Successful : Boolean) return Integer
   is
      Host : constant String := Hostname_From_URL (URL);
   begin
      if Host = "" then
         return -1;
      end if;
      return Stabbypossum_Instance_Auto_Block.Record_Delivery_Result
        (Base        => To_String (Config.Basedir),
         Remote_Host => Host,
         Successful  => Successful);
   end Instance_Policy_Delivery_Record;

   function Instance_Handle_Signed_Activity
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Actor_URL : String) return Integer
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Handle_Signed_Activity
        (Base        => To_String (Config.Basedir),
         Actor_URL   => Actor_URL,
         Remote_Host => Hostname_From_URL (Actor_URL));
   end Instance_Handle_Signed_Activity;

   function Seconds_Since_Instance_Sweep
     (Base  : String;
      State : Stabbypossum_Instance_Auto_Block.Automatic_State)
      return Stabbypossum_Sweep_Schedule.Clock_Seconds
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Seconds_Since_Sweep (Base, State);
   end Seconds_Since_Instance_Sweep;

   procedure Map_Instances_In_Automatic_State
     (Base    : String;
      State   : Stabbypossum_Instance_Auto_Block.Automatic_State;
      Limit   : Natural;
      Visited : out Natural;
      Visit   : not null access procedure (Host : String))
   is
   begin
      Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
        (Base, State, Limit, Visited, Visit);
   end Map_Instances_In_Automatic_State;

   function Instance_Block
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Instance : String) return Integer
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Block
        (Base     => To_String (Config.Basedir),
         Instance => Instance,
         Host     => Hostname_From_URL (Instance));
   end Instance_Block;

   function Instance_Unblock
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Instance : String) return Integer
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Unblock
        (Base => To_String (Config.Basedir),
         Host => Hostname_From_URL (Instance));
   end Instance_Unblock;

   function Is_Instance_Blocked
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Is_Blocked
        (Base => To_String (Config.Basedir),
         Host => Hostname_From_URL (URL));
   end Is_Instance_Blocked;

   function Is_Instance_Manually_Blocked
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Is_Manually_Blocked
        (Base => To_String (Config.Basedir),
         Host => Hostname_From_URL (URL));
   end Is_Instance_Manually_Blocked;

   function Is_Instance_Automatically_Blocked
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Is_Automatically_Blocked
        (Base => To_String (Config.Basedir),
         Host => Hostname_From_URL (URL));
   end Is_Instance_Automatically_Blocked;

   function Is_Instance_Administratively_Passed
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean
   is
   begin
      return Stabbypossum_Instance_Auto_Block.Is_Administratively_Passed
        (Base => To_String (Config.Basedir),
         Host => Hostname_From_URL (URL));
   end Is_Instance_Administratively_Passed;


   function Enqueue_Output
     (Config   : Stabbypossum_Server_Config.Server_Config;
      User     : Stabbypossum_Storage.User;
      Message  : Stabbypossum_JSON.Value;
      Inbox    : String;
      Retries  : Natural := 0;
      P_Status : Integer := 0;
      No_Retry : Boolean := False;
      Target_Actor : String := "") return Boolean
   is
      Actor_Prefix : constant String := To_String (User.Actor) & "/";
      pragma Unreferenced (Retries);
   begin
      if not Moved_Allows (User, Message) then
         Note_Moved_Drop (User, Message);
         return True;
      elsif Inbox'Length >= Actor_Prefix'Length
        and then Inbox (Inbox'First .. Inbox'First + Actor_Prefix'Length - 1)
          = Actor_Prefix
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "storage.queue",
            Event   => "output-refused",
            Reason  => "self-inbox",
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 5242,
            Site    => "xulf-21d3c9cc-4350-4209-9310-fde9be0b8860",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
              & Stabbypossum_Log.Field ("inbox", Inbox)
              & Stabbypossum_Log.Field ("actor-prefix", Actor_Prefix),
            Required_Fields => "uid,actor,inbox,actor-prefix");
         return True;
      elsif Stabbypossum_Dead_Instances.Is_Dead (Inbox) then
         --  Nothing is queued for an instance that is not there, and one
         --  line a day says so.  The post did not reach it, and its
         --  receipt says so.
         Stabbypossum_Delivery_Receipts.Note
           (To_String (Config.Basedir), To_String (User.UID),
            Stabbypossum_Delivery_Receipts.Post_ID (Message), Inbox,
            Stabbypossum_Delivery_Receipts.Failed);
         if Stabbypossum_Dead_Instances.Should_Log_Drop (Inbox) then
            Stabbypossum_Log.Warn_XULF
              (Context => "storage.queue",
               Event   => "output-refused",
               Reason  => "dead-instance",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 1,
               Site    => "xulf-6c8e1f43-0a95-4b72-9d3e-5f2a7b1c8e04",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("inbox", Inbox)
                 & Stabbypossum_Log.Field ("once-per", "day")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,inbox,once-per,retry");
         end if;
         return True;
      end if;

      return Stabbypossum_Queue_Publisher.Publish_Output
        (To_String (Config.Basedir),
         To_String (User.UID),
         To_String (User.Actor),
         Message,
         Inbox,
         P_Status,
         No_Retry,
         Target_Actor);
   end Enqueue_Output;

   function Enqueue_Webmention
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_Webmention
        (To_String (Config.Basedir), Message);
   end Enqueue_Webmention;

   function Enqueue_Purge
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_Purge
        (To_String (Config.Basedir));
   end Enqueue_Purge;

   function Enqueue_Fsck
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_Fsck
        (To_String (Config.Basedir));
   end Enqueue_Fsck;

   function Enqueue_RSS_Hashtag_Poll
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_RSS_Hashtag_Poll
        (To_String (Config.Basedir));
   end Enqueue_RSS_Hashtag_Poll;

   function Enqueue_Ntfy
     (Config      : Stabbypossum_Server_Config.Server_Config;
      User        : Stabbypossum_Storage.User;
      Message     : String;
      Ntfy_Server : String;
      Ntfy_Token  : String;
      Event_ID    : String := "") return Boolean
   is
      pragma Unreferenced (Config);
   begin
      pragma Unreferenced (Ntfy_Server, Ntfy_Token);
      return Stabbypossum_Queue_Publisher.Publish_Ntfy
        (Spool_Base (User), To_String (User.UID), Message, Event_ID);
   end Enqueue_Ntfy;

   function Enqueue_Email
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Message : Stabbypossum_JSON.Value;
      Retries : Natural := 0;
      Event_ID : String := "") return Boolean
   is
      pragma Unreferenced (Retries);
   begin
      if not Stabbypossum_Email_Delivery.Enabled (Config) then
         return True;
      end if;
      return Stabbypossum_Queue_Publisher.Publish_Email
        (To_String (Config.Basedir), Message, Event_ID);
   end Enqueue_Email;

   function Enqueue_Message
     (User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value;
      Retries : Natural := 0) return Boolean
   is
      pragma Unreferenced (Retries);
   begin
      if not Moved_Allows (User, Message) then
         Note_Moved_Drop (User, Message);
         return True;
      end if;
      return Stabbypossum_Queue_Publisher.Publish_User_Message
        (Spool_Base (User), To_String (User.UID), Message);
   end Enqueue_Message;

   function Enqueue_Actor_Refresh
     (User  : Stabbypossum_Storage.User;
      Actor : String;
      Forward_Seconds : Integer := 0) return Boolean
   is
      Forward_Delay : constant Natural :=
        Natural (Integer'Max (0, Forward_Seconds));
   begin
      return Stabbypossum_Queue_Publisher.Publish_Actor_Refresh
        (Spool_Base (User), To_String (User.UID), Actor, Forward_Delay);
   end Enqueue_Actor_Refresh;

   function Enqueue_Object_Request
     (User : Stabbypossum_Storage.User;
      ID   : String;
      Forward_Seconds : Integer := 0;
      Deliver_Home : Boolean := False) return Boolean
   is
      Forward_Delay : constant Natural :=
        Natural (Integer'Max (0, Forward_Seconds));
   begin
      return Stabbypossum_Queue_Publisher.Publish_Object_Request
        (Spool_Base (User), To_String (User.UID), ID, Forward_Delay,
         Deliver_Home);
   end Enqueue_Object_Request;

   function Enqueue_Verify_Links
     (User : Stabbypossum_Storage.User) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_Verify_Links
        (Spool_Base (User), To_String (User.UID));
   end Enqueue_Verify_Links;

   function User_Links
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "links.json");
      Value : Stabbypossum_JSON.Value;
   begin
      if not Stabbypossum_FS.Exists (Path) then
         return Create_Object;
      end if;

      Value := Read (Read_File (Path));
      if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value then
         return Value;
      end if;

      return Create_Object;
   exception
      when others =>
         return Stabbypossum_JSON.Create_Object;
   end User_Links;

   function Write_User_Links
     (User  : Stabbypossum_Storage.User;
      Links : Stabbypossum_JSON.Value) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "links.json");
   begin
      return Write_JSON_File (Path, Links, True);
   end Write_User_Links;

   function Enqueue_Collect_Outbox
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_Collect_Outbox
        (Spool_Base (User), To_String (User.UID), Actor);
   end Enqueue_Collect_Outbox;

   function Enqueue_Account_Import
     (User      : Stabbypossum_Storage.User;
      Operation : String;
      Account   : String;
      Batch     : String) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_Account_Import
        (Spool_Base (User), To_String (User.UID), Operation, Account, Batch);
   end Enqueue_Account_Import;

   function Enqueue_Collect_Replies
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean
   is
   begin
      return Stabbypossum_Queue_Publisher.Publish_Collect_Replies
        (Spool_Base (User), To_String (User.UID), ID);
   end Enqueue_Collect_Replies;

   function Enqueue_Close_Question
     (User : Stabbypossum_Storage.User;
      ID   : String;
      Forward_Seconds : Integer := 0) return Boolean
   is
      Forward_Delay : constant Natural :=
        Natural (Integer'Max (0, Forward_Seconds));
   begin
      return Stabbypossum_Queue_Publisher.Publish_Close_Question
        (Spool_Base (User), To_String (User.UID), ID, Forward_Delay);
   end Enqueue_Close_Question;

   type Purge_Locality is (Purge_All_Objects, Purge_Local_Only,
                           Purge_Remote_Only);

   function Local_Delivery_Timeline_Name
     (Timeline : Stabbypossum_Local_Delivery.Timeline_Kind) return String
   is
   begin
      case Timeline is
         when Stabbypossum_Local_Delivery.Federated_Timeline =>
            return "federated";
         when Stabbypossum_Local_Delivery.Home_Timeline =>
            return "home";
         when Stabbypossum_Local_Delivery.Notifications_Timeline =>
            return "notifications";
         when Stabbypossum_Local_Delivery.Groups_Timeline =>
            return "groups";
         when Stabbypossum_Local_Delivery.Authored_Timeline =>
            return "authored";
      end case;
   end Local_Delivery_Timeline_Name;

   function Is_Config_Local_ID
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
      Base : constant String := To_String (Config.Baseurl);
   begin
      return Base /= ""
        and then ID'Length > Base'Length
        and then ID (ID'First .. ID'First + Base'Length - 1) = Base
        and then ID (ID'First + Base'Length) = '/';
   exception
      when others =>
         return False;
   end Is_Config_Local_ID;

   function Publish_Purge_Delete
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Target   : Stabbypossum_Local_Delivery.Delivery_Target;
      UID      : String;
      Timeline : Stabbypossum_Local_Delivery.Timeline_Kind;
      ID       : String) return Boolean
   is
      use type Stabbypossum_Local_Delivery_Purge.Delete_Preparation_Status;
      Entry_Key : Unbounded_String;
      Mutation_Key : Unbounded_String;
      Prepared : Stabbypossum_Local_Delivery_Purge.Delete_Preparation_Status;
      Empty_Projection : constant Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Create_Object;
   begin
      Stabbypossum_Local_Delivery_Purge.Prepare_Delete
        (Target, ID, Entry_Key, Mutation_Key, Prepared);
      if Prepared = Stabbypossum_Local_Delivery_Purge.Delete_Not_Found then
         return True;
      elsif Prepared /= Stabbypossum_Local_Delivery_Purge.Delete_Ready then
         Stabbypossum_Log.Error_XULF
           (Context => "storage.purge.local-delivery",
            Event   => "delete-not-published",
            Reason  =>
              (if Prepared =
                    Stabbypossum_Local_Delivery_Purge.Delete_Order_Exhausted
               then "mutation-order-exhausted"
               else "entry-state-indeterminate"),
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field
                ("timeline", Local_Delivery_Timeline_Name (Timeline))
              & Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field
                ("prepare-status",
                 Stabbypossum_Local_Delivery_Purge.Delete_Preparation_Status'Image
                   (Prepared))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields =>
              "timeline,uid,object-id,prepare-status,retry");
         return False;
      end if;

      return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
        (Base            => To_String (Config.Basedir),
         UID             => UID,
         Parent_Job_ID   =>
           "purge:" & Local_Delivery_Timeline_Name (Timeline) & ":"
           & UID & ":" & MD5_Hex (ID) & ":" & To_String (Mutation_Key),
         Timeline        => Timeline,
         Operation       => Stabbypossum_Local_Delivery.Delete_Operation,
         Entry_Key       => To_String (Entry_Key),
         Mutation_Key    => To_String (Mutation_Key),
         Entry_ID        => ID,
         Object_ID       => ID,
         Revision        => "",
         Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
         Projection      => Empty_Projection);
   exception
      when others =>
         return False;
   end Publish_Purge_Delete;

   procedure Purge_Local_Delivery_Target
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Target   : Stabbypossum_Local_Delivery.Delivery_Target;
      UID      : String;
      Timeline : Stabbypossum_Local_Delivery.Timeline_Kind;
      Days     : Natural;
      Locality : Purge_Locality;
      Deleted  : out Stabbypossum_JSON.Value;
      Complete : out Boolean)
   is
      use Stabbypossum_JSON;
      package ID_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);
      Expired : ID_Sets.Set;
      Scanned : Boolean;
      Cutoff  : Ada.Calendar.Time;

      procedure Log_Failure (Reason, ID : String) is
      begin
         Stabbypossum_Log.Error_XULF
           (Context => "storage.purge.local-delivery",
            Event   => "target-incomplete",
            Reason  => Reason,
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field
                ("timeline", Local_Delivery_Timeline_Name (Timeline))
              & Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "timeline,uid,object-id,retry");
      end Log_Failure;

      --  An expired entry, as its name says: the earlier of its post's
      --  date and its arrival is before the cutoff.
      procedure Consider (Object_ID : String) is
         Is_Local : constant Boolean := Is_Config_Local_ID (Config, Object_ID);
      begin
         if Object_ID /= ""
           and then (case Locality is
                       when Purge_All_Objects => True,
                       when Purge_Local_Only => Is_Local,
                       when Purge_Remote_Only => not Is_Local)
         then
            Expired.Include (Object_ID);
         end if;
      end Consider;
   begin
      Deleted := Stabbypossum_JSON.Create_Array;
      Complete := True;
      if Days = 0 then
         return;
      end if;
      Cutoff := Ada.Calendar.Clock - Duration (Days * 24 * 3600);

      Stabbypossum_Local_Delivery.Scan_Expired
        (Target, Cutoff, Consider'Access, Scanned);
      if not Scanned then
         --  What was read is still purged: an unreadable record does not
         --  keep the readable ones past their days.
         Complete := False;
         Log_Failure ("state-scan-incomplete", "n/a");
      end if;

      for ID of Expired loop
         if Publish_Purge_Delete (Config, Target, UID, Timeline, ID) then
            Append (Deleted, Create (ID));
         else
            Complete := False;
            Log_Failure ("delete-publication-failed", ID);
         end if;
      end loop;
   exception
      when others =>
         Complete := False;
         Log_Failure ("target-purge-exception", "n/a");
   end Purge_Local_Delivery_Target;

   function File_Older_Than (Path : String; Days : Natural) return Boolean is
      Cutoff : constant Ada.Calendar.Time :=
        Ada.Calendar.Clock - Duration (Days * 24 * 3600);
   begin
      return Days /= 0
        and then Stabbypossum_FS.Exists (Path)
        and then Stabbypossum_FS.Modification_Time (Path) < Cutoff;
   exception
      when others =>
         return False;
   end File_Older_Than;

   procedure Purge_Dir
     (Dir   : String;
      Days  : Natural;
      Count : in out Natural)
   is
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry  : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Ordinary_File => True, others => False];
   begin
      if Days = 0 or else not Stabbypossum_FS.Exists (Dir) then
         return;
      end if;

      Stabbypossum_FS.Start_Search (Search, Dir, "*", Filter);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
         declare
            Path : constant String := Ada.Directories.Full_Name (Dir_Entry);
         begin
            if File_Older_Than (Path, Days) then
               Stabbypossum_FS.Delete_File (Path);
               Count := Count + 1;
            end if;
         exception
            when others =>
               null;
         end;
      end loop;
      Stabbypossum_FS.End_Search (Search);
   exception
      when others =>
         null;
   end Purge_Dir;

   function Index_Target_Exists
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Value     : String;
      MD5_Value : Boolean) return Boolean
   is
   begin
      if Value = "" then
         return False;
      elsif MD5_Value then
         return Stabbypossum_FS.Exists (Object_Path_By_MD5 (Config, Value));
      else
         return Object_Exists (Config, Value);
      end if;
   end Index_Target_Exists;

   function Index_GC
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Path      : String;
      MD5_Value : Boolean := False) return Natural
   is
      Lines : constant Line_Vectors.Vector := Read_Text_Lines
        (Path, Trim_Lines => False, Skip_Empty => False);
      Removed : Natural := 0;
      Kept    : Natural := 0;
      Output  : Unbounded_String;
      Root    : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      if Lines.Is_Empty then
         return 0;
      end if;

      for Cursor in Lines.First_Index .. Lines.Last_Index loop
         declare
            Line : constant String := To_String (Lines.Element (Cursor));
         begin
            if Index_Target_Exists (Config, Line, MD5_Value) then
               Append (Output, Line);
               Append (Output, ASCII.LF);
               Kept := Kept + 1;
            else
               Removed := Removed + 1;
            end if;
         end;
      end loop;

      if Kept = 0 then
         if Delete_File_If_Exists (Path) then
            null;
         end if;
      else
         if not Stabbypossum_FS.Write_Exact_Text_File_Under
           (Root, Path, To_String (Output), Overwrite => True)
         then
            return Removed;
         end if;
      end if;

      return Removed;
   exception
      when others =>
         return Removed;
   end Index_GC;

   --  Without Collected, every timeline is listed for this object; with
   --  it, they are asked through References.
   function Referenced
     (Config     : Stabbypossum_Server_Config.Server_Config;
      MD5        : String;
      Collected  : Boolean;
      References : Object_References) return Boolean
   is
      use type Stabbypossum_Local_Delivery_Purge.Reference_Status;
      use type Stabbypossum_Purge_Helpers.Reference_Probe;
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Object_Pathname : constant String := Object_Path_By_MD5 (Config, MD5);
      Object : Stabbypossum_JSON.Value;
      ID : Unbounded_String;
      Probe : Stabbypossum_Purge_Helpers.Reference_Probe :=
        Stabbypossum_Purge_Helpers.Reference_Absent;
      Scan_Complete : Boolean := True;

      procedure Log_Indeterminate
        (Reason   : String;
         Timeline : String;
         Owner    : String := "")
      is
      begin
         Stabbypossum_Log.Warn_XULF
           (Context => "storage.purge.reference",
            Event   => "object-retained",
            Reason  => Reason,
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("object-md5", MD5)
              & Stabbypossum_Log.Field ("object-id", To_String (ID))
              & Stabbypossum_Log.Field ("timeline", Timeline)
              & Stabbypossum_Log.Field ("owner", Owner)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields =>
              "object-md5,object-id,timeline,owner,retry");
      end Log_Indeterminate;

      procedure Probe_Target
        (Target   : Stabbypossum_Local_Delivery.Delivery_Target;
         Timeline : String;
         Owner    : String := "")
      is
         Status : Stabbypossum_Local_Delivery_Purge.Reference_Status;
      begin
         if Probe = Stabbypossum_Purge_Helpers.Reference_Found then
            return;
         end if;
         Stabbypossum_Local_Delivery_Purge.Probe_Object
           (Target, To_String (ID), Status);
         case Status is
            when Stabbypossum_Local_Delivery_Purge.Reference_Found =>
               Probe := Stabbypossum_Purge_Helpers.Reference_Found;
            when Stabbypossum_Local_Delivery_Purge.Reference_Absent =>
               null;
            when Stabbypossum_Local_Delivery_Purge.Reference_Indeterminate =>
               Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
               Log_Indeterminate
                 ("local-delivery-reference-probe-indeterminate",
                  Timeline,
                  Owner);
         end case;
      end Probe_Target;

      procedure Probe_User (Path : String) is
         UID : constant String := Ada.Directories.Simple_Name (Path);
         User : Stabbypossum_Storage.User;
      begin
         if Probe = Stabbypossum_Purge_Helpers.Reference_Found then
            return;
         elsif UID = "." or else UID = ".." or else UID = Federated_UID then
            --  The federated user's Home is the federated timeline, asked
            --  on its own.
            return;
         elsif not Stabbypossum_FS.Exists_Under
             (To_String (Config.Basedir), Ada.Directories.Compose (Path, "user.json"))
           and then not Stabbypossum_FS.Exists_Under
             (To_String (Config.Basedir), Ada.Directories.Compose (Path, "maildir-v1"))
         then
            --  A folder with no account and no timeline is not a user: it
            --  holds no reference, and must not keep every object alive.
            --  A real user that cannot be opened stays indeterminate.
            return;
         elsif not Open_User (Config, UID, User) then
            Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
            Scan_Complete := False;
            Log_Indeterminate
              ("local-user-reference-probe-unavailable", "all", UID);
            return;
         end if;

         Probe_Target
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Home_Timeline),
            "home", UID);
         Probe_Target
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Notifications_Timeline),
            "notifications", UID);
         Probe_Target
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Groups_Timeline),
            "groups", UID);
         Probe_Target
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Authored_Timeline),
            "authored", UID);
      exception
         when others =>
            Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
            Scan_Complete := False;
            Log_Indeterminate
              ("local-user-reference-probe-exception", "all", UID);
      end Probe_User;
   begin
      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Config.Basedir), Object_Pathname)
      is
         when Stabbypossum_FS.Probe_Missing =>
            return False;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Log_Indeterminate
              ("canonical-object-probe-indeterminate", "all");
            return True;
         when Stabbypossum_FS.Probe_Present =>
            null;
      end case;

      --  A present but unreadable/malformed canonical object cannot be
      --  proven unreferenced.  Retain it rather than converting I/O failure
      --  into destructive absence.
      if not Get_Object_By_MD5 (Config, MD5, Object) then
         Log_Indeterminate ("canonical-object-read-failed", "all");
         return True;
      end if;
      ID := To_Unbounded_String (String_Field (Object, "id"));
      if To_String (ID) = ""
        and then Stabbypossum_JSON.Has_Field (Object, "subject")
        and then Stabbypossum_JSON.Has_Field (Object, "links")
      then
         --  A cached webfinger answer, stored under "webfinger:<query>":
         --  no timeline holds it, and a stale one is asked again.
         return False;
      elsif To_String (ID) = "" then
         Log_Indeterminate ("canonical-object-id-missing", "all");
         return True;
      end if;

      if Collected then
         --  The answers Probe_Target gives: an identity too long for a
         --  timeline lookup proves nothing; one a live copy holds is
         --  found; one no copy holds is absent only when every timeline
         --  was read (the one that was not is logged where it was).
         if Length (ID) >
           Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
         then
            Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
            Log_Indeterminate
              ("local-delivery-reference-probe-indeterminate", "all");
         elsif Stabbypossum_Object_Keys.Contains
           (References.Keys,
            Stabbypossum_Object_Keys.Of_Identity (To_String (ID)))
         then
            Probe := Stabbypossum_Purge_Helpers.Reference_Found;
         elsif not References.Complete then
            Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
         end if;
      else
         Probe_Target
           (Stabbypossum_Local_Delivery.Federated_Target (Config), "federated");
      end if;
      if not Collected
        and then Probe /= Stabbypossum_Purge_Helpers.Reference_Found
      then
         case Stabbypossum_FS.Probe_Path_Under
           (To_String (Config.Basedir), User_Root)
         is
            when Stabbypossum_FS.Probe_Missing =>
               null;
            when Stabbypossum_FS.Probe_Indeterminate =>
               Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
               Scan_Complete := False;
               Log_Indeterminate
                 ("local-user-root-probe-indeterminate", "all");
            when Stabbypossum_FS.Probe_Present =>
               Scan_Complete :=
                 Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
                   (User_Root, Probe_User'Access);
               if not Scan_Complete then
                  Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
                  Log_Indeterminate
                    ("local-user-enumeration-incomplete", "all");
               end if;
         end case;
      end if;

      if Probe = Stabbypossum_Purge_Helpers.Reference_Absent then
         --  During cutover an authentic retained SNAC cache remains a live
         --  reference until migration retires it.  This fallback may be
         --  removed only with the rest of the legacy storage reader.
         Scan_Complete := True;
         declare
            procedure Probe_Legacy_User (Path : String) is
               procedure Probe_Cache (Name : String) is
                  Cache_Path : constant String :=
                    Ada.Directories.Compose
                      (Ada.Directories.Compose (Path, Name), MD5 & ".json");
               begin
                  if Probe = Stabbypossum_Purge_Helpers.Reference_Found then
                     return;
                  end if;

                  case Stabbypossum_FS.Probe_Path_Under (Path, Cache_Path) is
                     when Stabbypossum_FS.Probe_Present =>
                        Probe := Stabbypossum_Purge_Helpers.Reference_Found;
                     when Stabbypossum_FS.Probe_Missing =>
                        null;
                     when Stabbypossum_FS.Probe_Indeterminate =>
                        Probe :=
                          Stabbypossum_Purge_Helpers.Reference_Indeterminate;
                        Scan_Complete := False;
                        Log_Indeterminate
                          ("legacy-cache-reference-probe-indeterminate",
                           Name,
                           Ada.Directories.Simple_Name (Path));
                  end case;
               end Probe_Cache;
            begin
               Probe_Cache ("private");
               Probe_Cache ("public");
               Probe_Cache ("pinned");
               Probe_Cache ("bookmark");
               Probe_Cache ("admire");
               Probe_Cache ("draft");
               Probe_Cache ("sched");
               Probe_Cache ("followers");
               Probe_Cache ("following");
            exception
               when others =>
                  Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
                  Scan_Complete := False;
            end Probe_Legacy_User;
         begin
            case Stabbypossum_FS.Probe_Path_Under
              (To_String (Config.Basedir), User_Root)
            is
               when Stabbypossum_FS.Probe_Present =>
                  Scan_Complete :=
                    Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
                      (User_Root, Probe_Legacy_User'Access);
                  if not Scan_Complete then
                     Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
                     Log_Indeterminate
                       ("legacy-user-reference-enumeration-incomplete", "all");
                  end if;
               when Stabbypossum_FS.Probe_Missing =>
                  null;
               when Stabbypossum_FS.Probe_Indeterminate =>
                  Probe := Stabbypossum_Purge_Helpers.Reference_Indeterminate;
                  Log_Indeterminate
                    ("legacy-user-root-probe-indeterminate", "all");
            end case;
         end;
      end if;

      return Stabbypossum_Purge_Helpers.Retain_Object (Probe);
   exception
      when others =>
         Log_Indeterminate ("object-reference-probe-exception", "all");
         return True;
   end Referenced;

   function Object_MD5_Referenced
     (Config : Stabbypossum_Server_Config.Server_Config;
      MD5    : String) return Boolean is
     (Referenced (Config, MD5, False, (others => <>)));

   function Object_MD5_Referenced
     (Config     : Stabbypossum_Server_Config.Server_Config;
      References : Object_References;
      MD5        : String) return Boolean is
     (Referenced (Config, MD5, True, References));

   procedure Collect_Object_References
     (Config     : Stabbypossum_Server_Config.Server_Config;
      References : out Object_References)
   is
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");

      procedure Unreadable (Reason, Timeline : String; Owner : String := "") is
      begin
         References.Complete := False;
         Stabbypossum_Log.Warn_XULF
           (Context => "storage.purge.reference",
            Event   => "objects-retained",
            Reason  => Reason,
            File    => "src/storage/stabbypossum_storage.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("timeline", Timeline)
              & Stabbypossum_Log.Field ("owner", Owner)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "timeline,owner,retry");
      end Unreadable;

      procedure Collect
        (Target   : Stabbypossum_Local_Delivery.Delivery_Target;
         Timeline : String;
         Owner    : String := "")
      is
         Complete : Boolean;
      begin
         Stabbypossum_Local_Delivery.Collect_Live_Objects
           (Target, References.Keys, Complete);
         if not Complete then
            Unreadable
              ("local-delivery-reference-probe-indeterminate", Timeline, Owner);
         end if;
      end Collect;

      --  The users Object_MD5_Referenced asks, skipped and refused alike.
      procedure Collect_User (Path : String) is
         UID : constant String := Ada.Directories.Simple_Name (Path);
         User : Stabbypossum_Storage.User;
      begin
         if UID = "." or else UID = ".." or else UID = Federated_UID then
            --  The federated user's Home is the federated timeline,
            --  collected on its own.
            return;
         elsif not Stabbypossum_FS.Exists_Under
             (To_String (Config.Basedir), Ada.Directories.Compose (Path, "user.json"))
           and then not Stabbypossum_FS.Exists_Under
             (To_String (Config.Basedir), Ada.Directories.Compose (Path, "maildir-v1"))
         then
            return;
         elsif not Open_User (Config, UID, User) then
            Unreadable ("local-user-reference-probe-unavailable", "all", UID);
            return;
         end if;
         Collect
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Home_Timeline),
            "home", UID);
         Collect
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Notifications_Timeline),
            "notifications", UID);
         Collect
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Groups_Timeline),
            "groups", UID);
         Collect
           (Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Authored_Timeline),
            "authored", UID);
      exception
         when others =>
            Unreadable ("local-user-reference-probe-exception", "all", UID);
      end Collect_User;
   begin
      References := (others => <>);
      Collect (Stabbypossum_Local_Delivery.Federated_Target (Config), "federated");
      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Config.Basedir), User_Root)
      is
         when Stabbypossum_FS.Probe_Missing =>
            null;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Unreadable ("local-user-root-probe-indeterminate", "all");
         when Stabbypossum_FS.Probe_Present =>
            if not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
                (User_Root, Collect_User'Access)
            then
               Unreadable ("local-user-enumeration-incomplete", "all");
            end if;
      end case;
      Stabbypossum_Object_Keys.Key_Sorting.Sort (References.Keys);
   exception
      when others =>
         Unreadable ("object-reference-collection-exception", "all");
   end Collect_Object_References;

   procedure Purge_Static
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Count  : in out Natural)
   is
      Static_Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "static");
      Config_JSON : constant Stabbypossum_JSON.Value := User_Config (User);
      Avatar : constant String := String_Field (Config_JSON, "avatar");
      Header : constant String := String_Field (Config_JSON, "header");
      Favicon : constant String := To_String (Config.Favicon_URL);
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry  : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Ordinary_File => True, others => False];

      function Static_URL (Name : String) return String is
      begin
         return To_String (User.Actor) & "/s/" & Name;
      end Static_URL;

      function Referenced_By_User_Config (Name : String) return Boolean is
         URL : constant String := Static_URL (Name);
      begin
         return Name = "style.css"
           or else Avatar = URL
           or else Header = URL
           or else Favicon = URL;
      end Referenced_By_User_Config;

      function Referenced_By_Emoji (Name : String) return Boolean is
         use Stabbypossum_JSON;

         URL : constant String := Static_URL (Name);
         Path : constant String :=
           Ada.Directories.Compose (To_String (Config.Basedir), "emojis.json");
         Data : Stabbypossum_JSON.Value;
         Found : Boolean := False;

         procedure Check (Key : String; Value : Stabbypossum_JSON.Value) is
            pragma Unreferenced (Key);
         begin
            if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value
              and then String'(Stabbypossum_JSON.Get (Value)) = URL
            then
               Found := True;
            end if;
         end Check;
      begin
         case Stabbypossum_FS.Probe_Path_Under
           (To_String (Config.Basedir), Path)
         is
            when Stabbypossum_FS.Probe_Missing =>
               return False;
            when Stabbypossum_FS.Probe_Indeterminate =>
               Stabbypossum_Log.Warn_XULF
                 (Context => "storage.purge.static",
                  Event   => "file-retained",
                  Reason  => "emoji-catalog-probe-indeterminate",
                  File    => "src/storage/stabbypossum_storage.adb",
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("path", Path)
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "uid,path,retry");
               return True;
            when Stabbypossum_FS.Probe_Present =>
               null;
         end case;

         Data := Read (Read_File (Path));

         if Stabbypossum_JSON.Kind (Data) = Stabbypossum_JSON.Object_Value then
            Stabbypossum_JSON.Iterate (Data, Check'Access);
         end if;

         return Found;
      exception
         when others =>
            --  An unreadable catalog cannot prove that the file is unused.
            return True;
      end Referenced_By_Emoji;

      function Referenced_By_Attachment (Name : String) return Boolean is
         use Stabbypossum_JSON;

         URL : constant String := Static_URL (Name);
         Alt_URL : constant String :=
           (if Name'Length > 4
              and then Name (Name'Last - 3 .. Name'Last) = ".txt"
            then Static_URL (Name (Name'First .. Name'Last - 4))
            else "");
         IDs : Stabbypossum_JSON.Value;
         More : Boolean;
         Query : Stabbypossum_Local_Timeline_Query.Query_Status;
      begin
         Stabbypossum_Local_Timeline_Query.Read_URIs
           (Target    => Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Authored_Timeline),
            Max_Items => Stabbypossum_Local_Timeline_Query.Max_Query_Items,
            URIs      => IDs,
            Has_More  => More,
            Status    => Query);
         if Query not in Stabbypossum_Local_Timeline_Query.Query_Read
           | Stabbypossum_Local_Timeline_Query.Query_Empty
           or else More
         then
            --  Maintenance fails safe: if the complete authored view cannot
            --  be proven, preserve the attachment instead of deleting it.
            return True;
         elsif Length (IDs) = 0 then
            return False;
         end if;

         for Cursor in 1 .. Length (IDs) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Get (IDs, Cursor);
               ID : constant String :=
                 (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                  then String'(Stabbypossum_JSON.Get (Item)) else "");
               Object : Stabbypossum_JSON.Value;
            begin
               if ID /= ""
                 and then Get_Object (Config, ID, Object)
                 and then Is_Local_ID
                   (User, String_Field (Object, "id", ID))
               then
                  declare
                     Attachments : constant Stabbypossum_JSON.Value :=
                       Object_Field (Object, "attachment");
                  begin
                     if Stabbypossum_JSON.Kind (Attachments) = Stabbypossum_JSON.Array_Value then
                        declare
                           Arr : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Attachments);
                        begin
                           for Index in 1 .. Length (Arr) loop
                              declare
                                 Attachment : constant Stabbypossum_JSON.Value :=
                                   Get (Arr, Index);
                                 Attachment_URL : constant String :=
                                   String_Field (Attachment, "url");
                              begin
                                 if Attachment_URL = URL
                                   or else
                                     (Alt_URL /= ""
                                      and then Attachment_URL = Alt_URL)
                                 then
                                    return True;
                                 end if;
                              end;
                           end loop;
                        end;
                     end if;
                  end;
               end if;
            end;
         end loop;

         return False;
      exception
         when others =>
            --  An incomplete authored-view scan cannot prove absence.
            return True;
      end Referenced_By_Attachment;
   begin
      if not Config.Purge_Static then
         return;
      end if;

      case Stabbypossum_FS.Probe_Path_Under
        (To_String (User.Basedir), Static_Dir)
      is
         when Stabbypossum_FS.Probe_Missing =>
            return;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Stabbypossum_Log.Warn_XULF
              (Context => "storage.purge.static",
               Event   => "scan-skipped",
               Reason  => "static-directory-probe-indeterminate",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("path", Static_Dir)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "uid,path,retry");
            return;
         when Stabbypossum_FS.Probe_Present =>
            null;
      end case;

      Stabbypossum_FS.Start_Search (Search, Static_Dir, "*", Filter);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
         declare
            Name : constant String := Ada.Directories.Simple_Name (Dir_Entry);
            Path : constant String := Ada.Directories.Full_Name (Dir_Entry);
         begin
            if not Referenced_By_User_Config (Name)
              and then not Referenced_By_Emoji (Name)
              and then not Referenced_By_Attachment (Name)
            then
               if Stabbypossum_FS.Delete_File_Under (Static_Dir, Path) then
                  Count := Count + 1;
               else
                  Stabbypossum_Log.Error_XULF
                    (Context => "storage.purge.static",
                     Event   => "delete-failed",
                     Reason  => "static-file-delete-not-confirmed",
                     File    => "src/storage/stabbypossum_storage.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("path", Path)
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "uid,path,retry");
               end if;
            end if;
         exception
            when others =>
               null;
         end;
      end loop;
      Stabbypossum_FS.End_Search (Search);
   exception
      when others =>
         null;
   end Purge_Static;

   procedure Append_Delete_Recipients_From_Index
     (Config : Stabbypossum_Server_Config.Server_Config;
      Path   : String;
      Result : in out Stabbypossum_JSON.Value;
      Values_Are_Objects : Boolean := False)
   is
      use Stabbypossum_JSON;
      Lines : constant Line_Vectors.Vector := Read_Text_Lines
        (Path, Trim_Lines => False, Skip_Empty => False);
   begin
      if Lines.Is_Empty then
         return;
      end if;

      for Cursor in Lines.First_Index .. Lines.Last_Index loop
         declare
            Value : constant String := To_String (Lines.Element (Cursor));
            Object : Stabbypossum_JSON.Value;
            Actor  : Unbounded_String := Null_Unbounded_String;
         begin
            if Value = "" then
               null;
            elsif Values_Are_Objects then
               if Get_Object (Config, Value, Object) then
                  Actor := To_Unbounded_String
                    (String_Field (Object, "attributedTo"));

                  if To_String (Actor) = "" then
                     Actor := To_Unbounded_String
                       (String_Field (Object, "actor"));
                  end if;

                  if To_String (Actor) /= "" then
                     Append (Result, Create (To_String (Actor)));
                  end if;
               end if;
            else
               Append (Result, Create (Value));
            end if;
         end;
      end loop;
   exception
      when others =>
         null;
   end Append_Delete_Recipients_From_Index;

   function Delete_Message
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Public_Address : constant String :=
        "https://www.w3.org/ns/activitystreams#Public";
      Path : constant String := Object_Path (Config, ID);
      Stem : constant String := Path (Path'First .. Path'Last - 5);
      Tombstone : Stabbypossum_JSON.Value := Create_Object;
      Message   : Stabbypossum_JSON.Value := Create_Object;
      To_List   : Stabbypossum_JSON.Value := Create_Array;
      Delete_ID : constant String :=
        ID & "/Delete_" & Tid;
   begin
      Tombstone := Stabbypossum_JSON.With_Field (Tombstone, "type", Stabbypossum_JSON.Create ("Tombstone"));
      Stabbypossum_JSON.Set_Field (Tombstone, "id", ID);

      Message := Stabbypossum_JSON.With_Field (Message, "@context", Stabbypossum_JSON.Create
        ("https://www.w3.org/ns/activitystreams"));
      Message := Stabbypossum_JSON.With_Field (Message, "type", Stabbypossum_JSON.Create ("Delete"));
      Stabbypossum_JSON.Set_Field (Message, "id", Delete_ID);
      Stabbypossum_JSON.Set_Field (Message, "actor", To_String (User.Actor));
      Stabbypossum_JSON.Set_Field (Message, "published", ISO_UTC_Now);
      Stabbypossum_JSON.Set_Field (Message, "object", Tombstone);

      Append (To_List, Create (Public_Address));
      Append_Delete_Recipients_From_Index
        (Config, Stem & "_l.idx", To_List);
      Append_Delete_Recipients_From_Index
        (Config, Stem & "_a.idx", To_List);
      Append_Delete_Recipients_From_Index
        (Config, Stem & "_c.idx", To_List, True);
      Stabbypossum_JSON.Set_Field (Message, "to", To_List);

      return Message;
   end Delete_Message;

   procedure Delete_Purged_Posts
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Days   : Natural)
   is
      Public_Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "public");
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Ordinary_File => True, others => False];
   begin
      if Days = 0 or else not Stabbypossum_FS.Exists (Public_Dir) then
         return;
      end if;

      Stabbypossum_FS.Start_Search (Search, Public_Dir, "*.json", Filter);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
         declare
            Path : constant String :=
              Ada.Directories.Full_Name (Dir_Entry);
            Ref  : Stabbypossum_JSON.Value;
            ID   : Unbounded_String := Null_Unbounded_String;
         begin
            if File_Older_Than (Path, Days) then
               Ref := Stabbypossum_JSON.Read (Read_File (Path));
               ID := To_Unbounded_String (String_Field (Ref, "id"));

               if To_String (ID) /= ""
                 and then Is_Local_ID (User, To_String (ID))
               then
                  declare
                     Delete_Msg : constant Stabbypossum_JSON.Value :=
                       Delete_Message (Config, User, To_String (ID));
                  begin
                     if not Enqueue_Message (User, Delete_Msg) then
                        Stabbypossum_Log.Error_XULF
                          (Context => "storage.purge",
                           Event   => "enqueue-failed",
                           Reason  => "purge-delete-enqueue-failed",
                           File    => "src/storage/stabbypossum_storage.adb",
                           Line    => 5857,
                           Extra   =>
                             Stabbypossum_Log.Field
                               ("uid", To_String (User.UID))
                             & Stabbypossum_Log.Field ("object-id", To_String (ID))
                             & Stabbypossum_Log.Field ("retry", "true"));
                     end if;
                  end;
               end if;
            end if;
         exception
            when others =>
               null;
         end;
      end loop;
      Stabbypossum_FS.End_Search (Search);
   exception
      when others =>
         null;
   end Delete_Purged_Posts;

   procedure Purge_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Complete : in out Boolean)
   is
      User_JSON : constant Stabbypossum_JSON.Value := User_Config (User);
      List_Dir  : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "list");
      User_Days : constant Natural := Natural_Field (User_JSON, "purge_days");
      Priv_Days : Natural := Config.Timeline_Purge_Days;
      Pub_Days  : Natural := Config.Local_Purge_Days;
      Count     : Natural := 0;
      Index_Count : Natural := 0;
      Search    : Stabbypossum_FS.Search_Type;
      Ent       : Ada.Directories.Directory_Entry_Type;
      Search_Started : Boolean := False;
      Home_Deleted : Stabbypossum_JSON.Value;
      Authored_Deleted : Stabbypossum_JSON.Value;
      Blog_Deleted : Stabbypossum_JSON.Value;
      Home_Complete : Boolean;
      Authored_Complete : Boolean;
      Blog_Complete : Boolean;
   begin
      if User_Days /= 0 then
         if Priv_Days = 0 or else User_Days < Priv_Days then
            Priv_Days := User_Days;
         end if;

         if Pub_Days = 0 or else User_Days < Pub_Days then
            Pub_Days := User_Days;
         end if;
      end if;

      if Config.Propagate_Local_Purge then
         Delete_Purged_Posts (Config, User, Pub_Days);
      end if;

      Purge_Local_Delivery_Target
        (Config   => Config,
         Target   => Stabbypossum_Local_Delivery.User_Target
           (User, Stabbypossum_Local_Delivery.Home_Timeline),
         UID      => To_String (User.UID),
         Timeline => Stabbypossum_Local_Delivery.Home_Timeline,
         Days     => Priv_Days,
         Locality => Purge_All_Objects,
         Deleted  => Home_Deleted,
         Complete => Home_Complete);
      Purge_Local_Delivery_Target
        (Config   => Config,
         Target   => Stabbypossum_Local_Delivery.User_Target
           (User, Stabbypossum_Local_Delivery.Authored_Timeline),
         UID      => To_String (User.UID),
         Timeline => Stabbypossum_Local_Delivery.Authored_Timeline,
         Days     => Pub_Days,
         Locality => Purge_Local_Only,
         Deleted  => Authored_Deleted,
         Complete => Authored_Complete);
      Purge_Local_Delivery_Target
        (Config   => Config,
         Target   => Stabbypossum_Local_Delivery.User_Target
           (User, Stabbypossum_Local_Delivery.Groups_Timeline),
         UID      => To_String (User.UID),
         Timeline => Stabbypossum_Local_Delivery.Groups_Timeline,
         Days     => Pub_Days,
         Locality => Purge_Local_Only,
         Deleted  => Blog_Deleted,
         Complete => Blog_Complete);
      Complete := Complete and Home_Complete
        and Authored_Complete and Blog_Complete;

      --  The receipts of a post go with the days its author keeps it.
      if Pub_Days > 0 then
         Stabbypossum_Delivery_Receipts.Expire
           (To_String (Config.Basedir), To_String (User.UID), Pub_Days);
      end if;

      --  A locally-authored status is one semantic object represented in
      --  several views.  Once local retention expires, publish tombstones
      --  for every possible status view before raw cache/object GC runs.
      for Index in 1 .. Stabbypossum_JSON.Length (Authored_Deleted) loop
         declare
            Item : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Get (Authored_Deleted, Index);
            ID : constant String :=
              (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
               then String'(Stabbypossum_JSON.Get (Item)) else "");
         begin
            if ID = "" then
               Complete := False;
            else
               declare
                  Published : constant Boolean := Publish_Purge_Delete
                    (Config,
                     Stabbypossum_Local_Delivery.User_Target
                       (User, Stabbypossum_Local_Delivery.Home_Timeline),
                     To_String (User.UID),
                     Stabbypossum_Local_Delivery.Home_Timeline,
                     ID);
               begin
                  Complete := Published and then Complete;
               end;
               declare
                  Published : constant Boolean := Publish_Purge_Delete
                    (Config,
                     Stabbypossum_Local_Delivery.User_Target
                       (User, Stabbypossum_Local_Delivery.Groups_Timeline),
                     To_String (User.UID),
                     Stabbypossum_Local_Delivery.Groups_Timeline,
                     ID);
               begin
                  Complete := Published and then Complete;
               end;
               declare
                  Published : constant Boolean := Publish_Purge_Delete
                    (Config,
                     Stabbypossum_Local_Delivery.Federated_Target (Config),
                     "",
                     Stabbypossum_Local_Delivery.Federated_Timeline,
                     ID);
               begin
                  Complete := Published and then Complete;
               end;
            end if;
         end;
      end loop;

      Purge_Dir
        (Ada.Directories.Compose (To_String (User.Basedir), "hidden"),
         Priv_Days,
         Count);
      Purge_Dir
        (Ada.Directories.Compose (To_String (User.Basedir), "private"),
         Priv_Days,
         Count);
      Purge_Dir
        (Ada.Directories.Compose (To_String (User.Basedir), "pending"),
         Priv_Days,
         Count);
      Purge_Dir
        (Ada.Directories.Compose (To_String (User.Basedir), "public"),
         Pub_Days,
         Count);
      Purge_Dir
        (Ada.Directories.Compose (To_String (User.Basedir), "admire"),
         Pub_Days,
         Count);

      Index_Count := Index_Count
        + Index_GC
          (Config,
           Ada.Directories.Compose (To_String (User.Basedir), "followers.idx"))
        + Index_GC
          (Config,
           Ada.Directories.Compose (To_String (User.Basedir), "pinned.idx"))
        + Index_GC
          (Config,
           Ada.Directories.Compose (To_String (User.Basedir), "bookmark.idx"))
        + Index_GC
          (Config,
           Ada.Directories.Compose (To_String (User.Basedir), "draft.idx"))
        + Index_GC
          (Config,
           Ada.Directories.Compose (To_String (User.Basedir), "sched.idx"))
        + Index_GC
          (Config,
           Ada.Directories.Compose (To_String (User.Basedir), "admire.idx"));

      if Stabbypossum_FS.Exists (List_Dir) then
         Stabbypossum_FS.Start_Search
           (Search, List_Dir, "*.idx",
            [Ada.Directories.Ordinary_File => True, others => False]);
         Search_Started := True;

         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Ent);
            Index_Count := Index_Count
              + Index_GC (Config, Ada.Directories.Full_Name (Ent), True);
         end loop;

         Stabbypossum_FS.End_Search (Search);
         Search_Started := False;
      end if;

      Purge_Static (Config, User, Count);

      Stabbypossum_Log.Debug_XULF
        (Context => "storage.purge",
         Event   => "user-purged",
         Reason  => "purge-user-complete",
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 5970,
         Site    => "xulf-a5cfcf3c-b069-5ee6-bb7c-46499c635a5d",
         Extra   =>
           Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("files", Count)
           & Stabbypossum_Log.Field ("index-entries", Index_Count),
         Required_Fields => "uid,files,index-entries");
   exception
      when others =>
         Complete := False;
         if Search_Started then
            Stabbypossum_FS.End_Search (Search);
         end if;
   end Purge_User;

   procedure Purge_Server
     (Config : Stabbypossum_Server_Config.Server_Config;
      Complete : in out Boolean)
   is
      Object_Dir : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "object");
      Tag_Dir : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "tag");
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry  : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Ordinary_File => True, others => False];
      Dir_Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];
      Count : Natural := 0;
      Index_Count : Natural := 0;
      Federated_Deleted : Stabbypossum_JSON.Value;
      Federated_Complete : Boolean;
   begin
      --  The historical object cache retained unreferenced remote statuses
      --  for seven days.  Apply the same policy to the semantic federated
      --  view, but never age local posts here: their per-user retention owns
      --  all local memberships.
      Purge_Local_Delivery_Target
        (Config   => Config,
         Target   => Stabbypossum_Local_Delivery.Federated_Target (Config),
         UID      => "",
         Timeline => Stabbypossum_Local_Delivery.Federated_Timeline,
         Days     => 7,
         Locality => Purge_Remote_Only,
         Deleted  => Federated_Deleted,
         Complete => Federated_Complete);
      Complete := Complete and Federated_Complete;

      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Config.Basedir), Object_Dir)
      is
         when Stabbypossum_FS.Probe_Missing =>
            null;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Complete := False;
            Stabbypossum_Log.Warn_XULF
              (Context => "storage.purge.object",
               Event   => "scan-skipped",
               Reason  => "object-directory-probe-indeterminate",
               File    => "src/storage/stabbypossum_storage.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("path", Object_Dir)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "path,retry");
         when Stabbypossum_FS.Probe_Present =>
            --  One listing of each timeline for the whole scan, where each
            --  object listed every timeline again: 22 minutes of CPU on
            --  the instance, and a whole listing alive all along.  The scan
            --  takes minutes and a copy can arrive for an old object during
            --  it (Add_Object does not rewrite an object it has), so each
            --  candidate is asked again against a second collection taken
            --  after the scan, just before the deletes.
            declare
               Candidates : Line_Vectors.Vector;
            begin
               declare
                  References : Object_References;
               begin
                  Collect_Object_References (Config, References);
                  Stabbypossum_FS.Start_Search
                    (Search, Object_Dir, "*.json", Filter);
                  while Stabbypossum_FS.More_Entries (Search) loop
                     Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
                     declare
                        Path : constant String :=
                          Ada.Directories.Full_Name (Dir_Entry);
                        Name : constant String :=
                          Ada.Directories.Simple_Name (Dir_Entry);
                        MD5  : constant String :=
                          Name (Name'First .. Name'Last - 5);
                     begin
                        if File_Older_Than (Path, 7)
                          and then not Object_MD5_Referenced
                            (Config, References, MD5)
                        then
                           Candidates.Append (To_Unbounded_String (MD5));
                        end if;
                     exception
                        when others =>
                           Complete := False;
                     end;
                  end loop;
                  Stabbypossum_FS.End_Search (Search);
               end;
               if not Candidates.Is_Empty then
                  declare
                     References : Object_References;
                  begin
                     Collect_Object_References (Config, References);
                     for Candidate of Candidates loop
                        declare
                           MD5  : constant String := To_String (Candidate);
                           Path : constant String :=
                             Ada.Directories.Compose
                               (Object_Dir, MD5 & ".json");
                        begin
                           --  Old again too: an Update may have rewritten
                           --  the object since the scan.
                           if File_Older_Than (Path, 7)
                             and then not Object_MD5_Referenced
                               (Config, References, MD5)
                           then
                              if Stabbypossum_FS.Delete_File_Under
                                  (Object_Dir, Path)
                              then
                                 Count := Count + 1;
                              else
                                 Complete := False;
                                 Stabbypossum_Log.Error_XULF
                                   (Context => "storage.purge.object",
                                    Event   => "delete-failed",
                                    Reason  =>
                                      "canonical-object-delete-not-confirmed",
                                    File    =>
                                      "src/storage/stabbypossum_storage.adb",
                                    Line    => 1,
                                    Extra   =>
                                      Stabbypossum_Log.Field ("path", Path)
                                      & Stabbypossum_Log.Field
                                          ("retry", "true"),
                                    Required_Fields => "path,retry");
                              end if;
                           end if;
                        exception
                           when others =>
                              Complete := False;
                        end;
                     end loop;
                  end;
               end if;
            end;

            Stabbypossum_FS.Start_Search (Search, Object_Dir, "*.bak", Filter);
            while Stabbypossum_FS.More_Entries (Search) loop
               Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
               declare
                  Path : constant String :=
                    Ada.Directories.Full_Name (Dir_Entry);
               begin
                  if not Stabbypossum_FS.Delete_File_Under (Object_Dir, Path) then
                     Complete := False;
                     Stabbypossum_Log.Error_XULF
                       (Context => "storage.purge.object",
                        Event   => "delete-failed",
                        Reason  => "object-backup-delete-not-confirmed",
                        File    => "src/storage/stabbypossum_storage.adb",
                        Line    => 1,
                        Extra   =>
                          Stabbypossum_Log.Field ("path", Path)
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "path,retry");
                  end if;
               exception
                  when others =>
                     Complete := False;
               end;
            end loop;
            Stabbypossum_FS.End_Search (Search);
      end case;

      -- Matches Stabbypossum_Session_Helpers.Max_Session_Age_Seconds (604800 =
      -- 7 days); a stale ui-session record is already rejected on lookup
      -- (lazy expiry), this just reclaims the disk space.
      Purge_Dir
        (Ada.Directories.Compose (To_String (Config.Basedir), "ui-session"),
         7,
         Count);

      if Stabbypossum_FS.Exists (Tag_Dir) then
         Stabbypossum_FS.Start_Search (Search, Tag_Dir, "*", Dir_Filter);
         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               Subdir : constant String :=
                 Ada.Directories.Full_Name (Dir_Entry);
               Search_Idx : Stabbypossum_FS.Search_Type;
               Idx_Entry  : Ada.Directories.Directory_Entry_Type;
            begin
               if Ada.Directories.Simple_Name (Dir_Entry) /= "."
                 and then Ada.Directories.Simple_Name (Dir_Entry) /= ".."
               then
                  Stabbypossum_FS.Start_Search
                    (Search_Idx, Subdir, "*.idx", Filter);
                  while Stabbypossum_FS.More_Entries (Search_Idx) loop
                     Stabbypossum_FS.Get_Next_Entry
                       (Search_Idx, Idx_Entry);
                     declare
                        Path : constant String :=
                          Ada.Directories.Full_Name (Idx_Entry);
                     begin
                        Index_Count := Index_Count
                          + Index_GC (Config, Path, True);

                        if not Stabbypossum_FS.Exists (Path) then
                           declare
                              Tag_Path : constant String :=
                                Path (Path'First .. Path'Last - 4) & ".tag";
                           begin
                              if Stabbypossum_FS.Exists (Tag_Path) then
                                 Stabbypossum_FS.Delete_File (Tag_Path);
                              end if;
                           end;
                        end if;
                     end;
                  end loop;
                  Stabbypossum_FS.End_Search (Search_Idx);
               end if;
            end;
         end loop;
         Stabbypossum_FS.End_Search (Search);
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "storage.purge",
         Event   => "server-purged",
         Reason  => "purge-server-complete",
         File    => "src/storage/stabbypossum_storage.adb",
         Line    => 6093,
         Site    => "xulf-6348996e-8d82-5abf-a92b-6ec6dc6370e9",
         Extra   =>
           Stabbypossum_Log.Field ("files", Count)
           & Stabbypossum_Log.Field ("index-entries", Index_Count),
         Required_Fields => "files,index-entries");
   exception
      when others =>
         Complete := False;
         null;
   end Purge_Server;

   function Purge_All
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry  : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];
      Complete : Boolean := True;
   begin
      if Stabbypossum_FS.Exists (User_Root) then
         Stabbypossum_FS.Start_Search (Search, User_Root, "*", Filter);
         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID : constant String :=
                 Ada.Directories.Simple_Name (Dir_Entry);
               User : Stabbypossum_Storage.User;
            begin
               if UID /= "."
                 and then UID /= ".."
                 and then Open_User (Config, UID, User)
               then
                  Purge_User (Config, User, Complete);
               end if;
            end;
         end loop;
         Stabbypossum_FS.End_Search (Search);
      end if;

      Purge_Server (Config, Complete);
      return Complete;
   exception
      when others =>
         return False;
   end Purge_All;

   procedure Data_Fsck_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User)
   is
      use Stabbypossum_JSON;
      Private_Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "private");
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Ordinary_File => True, others => False];
   begin
      if not Stabbypossum_FS.Exists (Private_Dir) then
         return;
      end if;

      Stabbypossum_FS.Start_Search (Search, Private_Dir, "*.json", Filter);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
         declare
            Private_Path : constant String :=
              Ada.Directories.Full_Name (Dir_Entry);
            Ref : constant Stabbypossum_JSON.Value :=
              Read (Read_File (Private_Path));
            ID : constant String := String_Field (Ref, "id");
            Public_Path : constant String := Cache_Path (User, "public", ID);
            Object : Stabbypossum_JSON.Value;
            Atto : Unbounded_String := Null_Unbounded_String;
         begin
            if ID /= ""
              and then not Stabbypossum_FS.Exists (Public_Path)
              and then Get_Object (Config, ID, Object)
            then
               Atto := To_Unbounded_String
                 (String_Field (Object, "attributedTo"));

               if To_String (Atto) = "" then
                  Atto := To_Unbounded_String
                    (String_Field (Object, "actor"));
               end if;

               if To_String (Atto) = To_String (User.Actor) then
                  if not Write_JSON_File (Public_Path, Object, True) then
                     Stabbypossum_Log.Error_XULF
                       (Context => "storage.fsck",
                        Event   => "public-link-failed",
                        Reason  => "write-public-link-failed",
                        File    => "src/storage/stabbypossum_storage.adb",
                        Line    => 6198,
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("object-id", ID)
                          & Stabbypossum_Log.Field ("path", Public_Path)
                          & Stabbypossum_Log.Field ("retry", "true"));
                  else
                     Stabbypossum_Log.Debug_XULF
                       (Context => "storage.fsck",
                        Event   => "public-link-fixed",
                        Reason  => "missing-public-link-fixed",
                        File    => "src/storage/stabbypossum_storage.adb",
                        Line    => 6187,
                        Site    => "xulf-505ebca6-b4cb-51ce-97b8-87ab84e30017",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("object-id", ID)
                          & Stabbypossum_Log.Field ("path", Public_Path),
                        Required_Fields => "uid,object-id,path");
                  end if;
               end if;
            end if;
         exception
            when others =>
               null;
         end;
      end loop;
      Stabbypossum_FS.End_Search (Search);
   exception
      when others =>
         null;
   end Data_Fsck_User;

   function Data_Fsck
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];
   begin
      if Stabbypossum_FS.Exists (User_Root) then
         Stabbypossum_FS.Start_Search (Search, User_Root, "*", Filter);
         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID : constant String :=
                 Ada.Directories.Simple_Name (Dir_Entry);
               User : Stabbypossum_Storage.User;
            begin
               if UID /= "."
                 and then UID /= ".."
                 and then Open_User (Config, UID, User)
               then
                  Data_Fsck_User (Config, User);
               end if;
            end;
         end loop;
         Stabbypossum_FS.End_Search (Search);
      end if;

      return True;
   exception
      when others =>
         return False;
   end Data_Fsck;
begin
   Random_Nonce.Reset (Generator);
end Stabbypossum_Storage;
