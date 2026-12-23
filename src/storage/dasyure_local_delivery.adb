with Dasyure_Legacy_Fields;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Generic_Array_Sort;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Dasyure_Base64;
with GNAT.SHA256;
with Dasyure_JSON; use Dasyure_JSON;

with Dasyure_FS;
with Dasyure_JSON_Lexical_Boundary;
with Dasyure_Log;
with Dasyure_Maildir;
with Dasyure_Maildir_Names;
with Dasyure_Timeline_Index;

--  A timeline is a Maildir (doc/timeline-maildir.md): one file per copy,
--  its state the folder it is in, all else in its name.  No file here is
--  shared by two jobs, and none counts or indexes the others.
package body Dasyure_Local_Delivery is
   use type Ada.Calendar.Time;
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_FS.Path_Probe_Status;
   use type Dasyure_JSON_Lexical_Boundary.Scan_Status;
   use type Dasyure_Local_Delivery_Helpers.Mutation_Decision;
   use type Dasyure_Local_Delivery_Helpers.Mutation_Operation;
   use type Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind;
   use type Dasyure_Local_Delivery_Helpers.Resolution_Mode;
   use type Dasyure_Local_Delivery_Helpers.Merge_Action;
   use type Dasyure_Local_Delivery_Helpers.Projection_Kind;
   use type Dasyure_Local_Delivery_Helpers.Timeline_Kind;
   use type Dasyure_Maildir.Copy_State;

   package Names renames Dasyure_Maildir_Names;
   package Maildir renames Dasyure_Maildir;

   Schema : constant Positive :=
     Dasyure_Local_Delivery_Helpers.Schema_Version;
   Max_Cursor_Wire_Bytes : constant Positive := 2_048;
   Cursor_Domain : constant String := "instance-timeline-cursor-v1";
   Tombstone_Days : constant := 7;

   function Timeline_Name (Timeline : Timeline_Kind) return String renames
     Dasyure_Local_Delivery_Helpers.Timeline_Name;

   function Projection_Name (Projection : Projection_Kind) return String
     renames Dasyure_Local_Delivery_Helpers.Projection_Name;

   function Null_Mutation return Timeline_Mutation is
     ((Target_Timeline => Federated_Timeline,
       Target_Owner    => Null_Unbounded_String,
       Operation       => Upsert_Operation,
       Entry_Key       => Null_Unbounded_String,
       Mutation_Key    => Null_Unbounded_String,
       Entry_ID        => Null_Unbounded_String,
       Object_ID       => Null_Unbounded_String,
       Revision        => Null_Unbounded_String,
       Projection_Type => Status_Projection,
       Projection      => Dasyure_JSON.Create_Null,
       Counter_Kind    => No_Counter,
       Counter_Value   => Null_Unbounded_String,
       Resolution      => Explicit_Resolution,
       Valid           => False));

   function Null_Cursor return Timeline_Cursor is
     ((Target_Timeline => Federated_Timeline,
       Target_Owner    => Null_Unbounded_String,
       Before_Key      => Null_Unbounded_String,
       Page_Hint       => Null_Unbounded_String,
       Valid           => False));

   function Sign_Cursor
     (Secret, Payload : String;
      Domain          : String := Cursor_Domain) return String
   is
      Context : GNAT.SHA256.Context :=
        GNAT.SHA256.HMAC_Initial_Context (Key => Secret);
   begin
      GNAT.SHA256.Update (Context, Domain & ASCII.NUL & Payload);
      return GNAT.SHA256.Digest (Context);
   end Sign_Cursor;

   function Base64URL_Encode (Value : String) return String is
      Encoded : String := Dasyure_Base64.Encode (Value);
      Last    : Natural := Encoded'Last;
   begin
      for Index in Encoded'Range loop
         if Encoded (Index) = '+' then
            Encoded (Index) := '-';
         elsif Encoded (Index) = '/' then
            Encoded (Index) := '_';
         end if;
      end loop;
      while Last >= Encoded'First and then Encoded (Last) = '=' loop
         Last := Last - 1;
      end loop;
      return (if Last < Encoded'First then "" else Encoded (Encoded'First .. Last));
   end Base64URL_Encode;

   function Base64URL_Decode (Value : String; Success : out Boolean)
      return String
   is
      Padding : constant Natural := (4 - Value'Length mod 4) mod 4;
      Encoded : String (1 .. Value'Length + Padding);
   begin
      Success := False;
      if Value = "" or else Value'Length > Max_Cursor_Wire_Bytes then
         return "";
      end if;
      for Offset in 0 .. Value'Length - 1 loop
         declare
            Ch : constant Character := Value (Value'First + Offset);
         begin
            if Ch = '-' then
               Encoded (Offset + 1) := '+';
            elsif Ch = '_' then
               Encoded (Offset + 1) := '/';
            elsif Ch in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' then
               Encoded (Offset + 1) := Ch;
            else
               return "";
            end if;
         end;
      end loop;
      if Padding > 0 then
         Encoded (Value'Length + 1 .. Encoded'Last) := [others => '='];
      end if;
      declare
         Decoded : constant String := Dasyure_Base64.Decode (Encoded);
      begin
         Success := True;
         return Decoded;
      end;
   exception
      when others =>
         Success := False;
         return "";
   end Base64URL_Decode;


   function Data_Field_Set_Valid (Data : Dasyure_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Value : Dasyure_JSON.Value) is
         pragma Unreferenced (Value);
      begin
         if Name not in
           "operation" | "timeline" | "entry_key" | "mutation_key" |
           "entry_id" | "object_id" | "revision" | "projection_kind" |
           "projection" | "counter" | "resolution"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      --  "counter" and "resolution" are the optional extra fields.
      if Dasyure_JSON.Kind (Data) /= Dasyure_JSON.Object_Value
        or else Field_Count (Data) /=
          9
          + (if Dasyure_JSON.Has_Field (Data, "counter") then 1 else 0)
          + (if Dasyure_JSON.Has_Field (Data, "resolution") then 1 else 0)
      then
         return False;
      end if;
      Dasyure_JSON.Iterate (Data, Check_Field'Access);
      return Valid;
   end Data_Field_Set_Valid;

   function Cursor_Field_Set_Valid (Value : Dasyure_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Item : Dasyure_JSON.Value) is
         pragma Unreferenced (Item);
      begin
         if Name not in
           "schema" | "timeline" | "owner" | "before_key" | "page_hint"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      if Dasyure_JSON.Kind (Value) /= Dasyure_JSON.Object_Value
        or else Field_Count (Value) /= 5
      then
         return False;
      end if;
      Dasyure_JSON.Iterate (Value, Check_Field'Access);
      return Valid;
   end Cursor_Field_Set_Valid;

   function Parse_Operation
     (Name  : String;
      Value : out Mutation_Operation) return Boolean
   is
   begin
      if Name = "upsert" then
         Value := Upsert_Operation;
         return True;
      elsif Name = "delete" then
         Value := Delete_Operation;
         return True;
      end if;
      Value := Upsert_Operation;
      return False;
   end Parse_Operation;

   function Parse_Projection
     (Name  : String;
      Value : out Projection_Kind) return Boolean
   is
   begin
      if Name = "status" then
         Value := Status_Projection;
         return True;
      elsif Name = "notification" then
         Value := Notification_Projection;
         return True;
      end if;
      Value := Status_Projection;
      return False;
   end Parse_Projection;

   function Text_Digest (Text : String) return String is
     (String (GNAT.SHA256.Message_Digest'(GNAT.SHA256.Digest (Text))));

   function Projection_Digest (Projection : Dasyure_JSON.Value) return String is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest (Write (Projection));
   begin
      return String (Digest);
   exception
      when Storage_Error =>
         raise;
      when others =>
         return "";
   end Projection_Digest;

   ---------------------------------------------------------------------------
   --  Where a timeline lives
   ---------------------------------------------------------------------------

   function Storage_Root (Target : Delivery_Target) return String is
     (To_String (Target.Storage_Root));

   --  The federated timeline is the Home of the system user federated
   --  (doc/federated-user.md): its Storage_Root is user/federated.
   function Maildir_Root (Target : Delivery_Target) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Storage_Root (Target), "maildir-v1"),
         (if Target.Timeline = Federated_Timeline then "home"
          else Timeline_Name (Target.Timeline))));

   --  Present while the timeline migrates from the earlier store.
   function Migrating_Marker (Target : Delivery_Target) return String is
     (Maildir_Root (Target) & ".migrating");

   --  The earlier store of this timeline, read by the migration only.
   function Legacy_Present (Target : Delivery_Target) return Boolean is
     (Dasyure_FS.Probe_Path_Under
        (Storage_Root (Target),
         Ada.Directories.Compose
           (Ada.Directories.Compose
              (Storage_Root (Target), "local-delivery-state-v1"),
            Timeline_Name (Target.Timeline))) /= Dasyure_FS.Probe_Missing
      or else Dasyure_FS.Probe_Path_Under
        (Storage_Root (Target),
         Ada.Directories.Compose
           (Ada.Directories.Compose (Storage_Root (Target), "timeline-v1"),
            Timeline_Name (Target.Timeline))) /= Dasyure_FS.Probe_Missing);

   function Ready (Target : Delivery_Target) return Boolean is
   begin
      if not Is_Valid (Target) then
         return False;
      end if;
      case Dasyure_FS.Probe_Path_Under
        (Storage_Root (Target), Migrating_Marker (Target))
      is
         when Dasyure_FS.Probe_Present | Dasyure_FS.Probe_Indeterminate =>
            return False;
         when Dasyure_FS.Probe_Missing =>
            null;
      end case;
      case Dasyure_FS.Probe_Path_Under
        (Storage_Root (Target), Maildir_Root (Target))
      is
         when Dasyure_FS.Probe_Present =>
            return True;
         when Dasyure_FS.Probe_Indeterminate =>
            return False;
         when Dasyure_FS.Probe_Missing =>
            --  A timeline never written before is ready; one with an
            --  earlier store waits for its migration.
            return not Legacy_Present (Target);
      end case;
   exception
      when others =>
         return False;
   end Ready;

   function Federated_Target
     (Config : Dasyure_Server_Config.Server_Config)
      return Delivery_Target
   is
      Root : constant String := To_String (Config.Basedir);
   begin
      return
        (Storage_Root => To_Unbounded_String
           (if Root = "" then ""
            else Ada.Directories.Compose
                   (Ada.Directories.Compose (Root, "user"), "federated")),
         Owner        => Null_Unbounded_String,
         Timeline     => Federated_Timeline,
         Valid        => Root /= "");
   end Federated_Target;

   function Move_Federated_Home
     (Config : Dasyure_Server_Config.Server_Config) return Boolean
   is
      Root : constant String := To_String (Config.Basedir);
      Old  : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Root, "maildir-v1"), "federated");
      Home : constant String := Maildir_Root (Federated_Target (Config));
   begin
      if not Dasyure_FS.Exists (Old) then
         return True;
      elsif Dasyure_FS.Exists (Home) then
         --  Both, as after a rollback that wrote the old folder again:
         --  every copy moves to its own place in Home, one name each, and
         --  one already there is kept; then the old folder goes.
         declare
            Left : Natural := 0;

            procedure Walk (From, To : String) is
               use Ada.Directories;
               Search : Search_Type;
               Item   : Directory_Entry_Type;
            begin
               Start_Search (Search, From, "");
               while More_Entries (Search) loop
                  Get_Next_Entry (Search, Item);
                  declare
                     Name : constant String := Simple_Name (Item);
                     Src  : constant String := Compose (From, Name);
                     Dst  : constant String := Compose (To, Name);
                  begin
                     if Name = "." or else Name = ".." then
                        null;
                     elsif Kind (Item) = Directory then
                        Create_Path (Dst);
                        Walk (Src, Dst);
                     elsif Exists (Dst) then
                        --  The same name is the same copy: key, state
                        --  and dates are in it.
                        Delete_File (Src);
                        Left := Left + 1;
                     else
                        Rename (Src, Dst);
                     end if;
                  end;
               end loop;
               End_Search (Search);
            end Walk;
         begin
            Walk (Old, Home);
            Ada.Directories.Delete_Tree (Old);
            Dasyure_Log.Info_XULF
              (Context => "local-delivery.migrate",
               Event   => "federated-merged",
               Reason  => "both-present",
               File    => "src/storage/dasyure_local_delivery.adb",
               Line    => 4,
               Extra   =>
                 Dasyure_Log.Field ("old", Old)
                 & Dasyure_Log.Field ("home", Home)
                 & Dasyure_Log.Field ("already-in-home", Left),
               Required_Fields => "old,home,already-in-home");
            return True;
         end;
      end if;
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Home));
      Ada.Directories.Rename (Old, Home);
      Dasyure_Log.Info_XULF
        (Context => "local-delivery.migrate",
         Event   => "federated-moved",
         Reason  => "federated-user-home",
         File    => "src/storage/dasyure_local_delivery.adb",
         Line    => 2,
         Extra   =>
           Dasyure_Log.Field ("old", Old)
           & Dasyure_Log.Field ("home", Home),
         Required_Fields => "old,home");
      return True;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "local-delivery.migrate",
            Event   => "federated-not-moved",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/storage/dasyure_local_delivery.adb",
            Line    => 3,
            Extra   =>
              Dasyure_Log.Field ("old", Old)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "old,retry");
         return False;
   end Move_Federated_Home;

   function User_Target
     (User     : Dasyure_Storage.User;
      Timeline : Timeline_Kind) return Delivery_Target
   is
      Root  : constant String := To_String (User.Basedir);
      Owner : constant String := To_String (User.UID);
      Valid : constant Boolean :=
        Timeline /= Federated_Timeline
        and then Root /= ""
        and then Dasyure_Local_Delivery_Helpers.Valid_Owner
          (Timeline, Owner);
   begin
      return
        (Storage_Root => To_Unbounded_String (Root),
         Owner        => To_Unbounded_String (Owner),
         Timeline     => Timeline,
         Valid        => Valid);
   end User_Target;

   function Is_Valid (Target : Delivery_Target) return Boolean is
   begin
      return Target.Valid
        and then To_String (Target.Storage_Root) /= ""
        and then Dasyure_Local_Delivery_Helpers.Valid_Owner
          (Target.Timeline, To_String (Target.Owner));
   end Is_Valid;

   procedure Create_Mutation
     (Target          : Delivery_Target;
      Operation       : Mutation_Operation;
      Entry_Key       : String;
      Mutation_Key    : String;
      Entry_ID        : String;
      Object_ID       : String;
      Revision        : String;
      Projection_Type : Projection_Kind;
      Projection      : Dasyure_JSON.Value;
      Result          : out Timeline_Mutation;
      Status          : out Decode_Status;
      Counter_Kind    : Counter_Delta_Kind := No_Counter;
      Counter_Value   : String := "";
      Resolution      : Resolution_Mode := Explicit_Resolution)
   is
      Projection_Text : Unbounded_String;
      Projection_Copy : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Empty           : Boolean := False;
      Projection_Scan : Dasyure_JSON_Lexical_Boundary.Scan_Report;
   begin
      Result := Null_Mutation;
      if not Is_Valid (Target) then
         Status := Invalid_Target;
         return;
      elsif Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value then
         Status := Invalid_Field_Type;
         return;
      end if;

      Projection_Text :=
        To_Unbounded_String (Write (Projection));
      Projection_Scan :=
        Dasyure_JSON_Lexical_Boundary.Scan_Object
          (To_String (Projection_Text),
           Dasyure_JSON_Lexical_Boundary.ActivityPub_Document);
      if Projection_Scan.Status =
        Dasyure_JSON_Lexical_Boundary.Scan_Internal_Error
      then
         Status := Decode_Operational_Error;
         return;
      elsif Projection_Scan.Status /=
        Dasyure_JSON_Lexical_Boundary.Scan_OK
      then
         Status := Invalid_Mutation_Shape;
         return;
      end if;
      Projection_Copy := Read
        (To_String (Projection_Text));
      Empty := Field_Count (Projection) = 0;

      if not Dasyure_Local_Delivery_Helpers.Mutation_Shape_Valid
        (Operation            => Operation,
         Timeline             => Target.Timeline,
         Projection           => Projection_Type,
         Entry_Key            => Entry_Key,
         Mutation_Key         => Mutation_Key,
         Entry_ID_Length      => Entry_ID'Length,
         Object_ID_Length     => Object_ID'Length,
         Revision             => Revision,
         Projection_Is_Object => True,
         Projection_Is_Empty  => Empty,
         Projection_Bytes     => Length (Projection_Text),
         Counter_Kind         => Counter_Kind,
         Counter_Value_Length => Counter_Value'Length,
         Resolution           => Resolution)
      then
         Status := Invalid_Mutation_Shape;
         return;
      elsif Operation = Upsert_Operation
        and then Counter_Kind = No_Counter
        and then Projection_Digest (Projection) /= Revision
      then
         Status := Invalid_Projection_Digest;
         return;
      end if;

      Result :=
        (Target_Timeline => Target.Timeline,
         Target_Owner    => Target.Owner,
         Operation       => Operation,
         Entry_Key       => To_Unbounded_String (Entry_Key),
         Mutation_Key    => To_Unbounded_String (Mutation_Key),
         Entry_ID        => To_Unbounded_String (Entry_ID),
         Object_ID       => To_Unbounded_String (Object_ID),
         Revision        => To_Unbounded_String (Revision),
         Projection_Type => Projection_Type,
         Projection      => Projection_Copy,
         Counter_Kind    => Counter_Kind,
         Counter_Value   => To_Unbounded_String (Counter_Value),
         Resolution      => Resolution,
         Valid           => True);
      Status := Decode_OK;
   exception
      when others =>
         Result := Null_Mutation;
         Status := Decode_Operational_Error;
   end Create_Mutation;

   procedure Decode_Mutation
     (Target : Delivery_Target;
      Data   : Dasyure_JSON.Value;
      Result : out Timeline_Mutation;
      Status : out Decode_Status)
   is
      Operation  : Mutation_Operation := Upsert_Operation;
      Projection : Projection_Kind := Status_Projection;
      Counter_Kind  : Counter_Delta_Kind := No_Counter;
      Counter_Value : Unbounded_String := Null_Unbounded_String;
      Resolution    : Resolution_Mode := Explicit_Resolution;
   begin
      Result := Null_Mutation;
      if not Is_Valid (Target) then
         Status := Invalid_Target;
         return;
      elsif not Data_Field_Set_Valid (Data) then
         Status := Invalid_Field_Set;
         return;
      elsif Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "operation"))
        /= Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "timeline"))
          /= Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "entry_key"))
          /= Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "mutation_key")) /=
          Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "entry_id"))
          /= Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "object_id"))
          /= Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "revision"))
          /= Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "projection_kind")) /=
          Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "projection"))
          /= Dasyure_JSON.Object_Value
      then
         Status := Invalid_Field_Type;
         return;
      elsif String_Field (Data, "timeline") /= Timeline_Name (Target.Timeline)
      then
         Status := Invalid_Target_Binding;
         return;
      elsif not Parse_Operation (String_Field (Data, "operation"), Operation)
        or else not Parse_Projection
          (String_Field (Data, "projection_kind"), Projection)
      then
         Status := Invalid_Mutation_Shape;
         return;
      end if;

      if Dasyure_JSON.Has_Field (Data, "counter") then
         declare
            Counter : constant Dasyure_JSON.Value :=
              Dasyure_JSON.Field (Data, "counter");
         begin
            if Dasyure_JSON.Kind (Counter) /= Dasyure_JSON.Object_Value
              or else Field_Count (Counter) /= 2
              or else not Is_String_Field (Counter, "kind")
              or else not Is_String_Field (Counter, "value")
            then
               Status := Invalid_Field_Type;
               return;
            end if;
            Counter_Kind := Dasyure_Local_Delivery_Helpers.Counter_From_Name
              (String_Field (Counter, "kind"));
            if Counter_Kind = No_Counter then
               Status := Invalid_Mutation_Shape;
               return;
            end if;
            Counter_Value :=
              To_Unbounded_String (String_Field (Counter, "value"));
         end;
      end if;

      if Dasyure_JSON.Has_Field (Data, "resolution") then
         if Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "resolution")) /=
           Dasyure_JSON.String_Value
         then
            Status := Invalid_Field_Type;
            return;
         elsif not Dasyure_Local_Delivery_Helpers.Valid_Resolution_Name
           (String_Field (Data, "resolution"))
         then
            Status := Invalid_Mutation_Shape;
            return;
         end if;
         Resolution := Dasyure_Local_Delivery_Helpers.Resolution_From_Name
           (String_Field (Data, "resolution"));
      end if;

      Create_Mutation
        (Target          => Target,
         Operation       => Operation,
         Entry_Key       => String_Field (Data, "entry_key"),
         Mutation_Key    => String_Field (Data, "mutation_key"),
         Entry_ID        => String_Field (Data, "entry_id"),
         Object_ID       => String_Field (Data, "object_id"),
         Revision        => String_Field (Data, "revision"),
         Projection_Type => Projection,
         Projection      => Dasyure_JSON.Field (Data, "projection"),
         Result          => Result,
         Status          => Status,
         Counter_Kind    => Counter_Kind,
         Counter_Value   => To_String (Counter_Value),
         Resolution      => Resolution);
   exception
      when others =>
         Result := Null_Mutation;
         Status := Decode_Operational_Error;
   end Decode_Mutation;

   function Make_Item (Mutation : Timeline_Mutation) return Dasyure_JSON.Value is
      Item : Dasyure_JSON.Value := Create_Object;
   begin
      Dasyure_JSON.Set_Field (Item, "entry_key", To_String (Mutation.Entry_Key));
      Dasyure_JSON.Set_Field (Item, "mutation_key", To_String (Mutation.Mutation_Key));
      Dasyure_JSON.Set_Field (Item, "entry_id", To_String (Mutation.Entry_ID));
      Dasyure_JSON.Set_Field (Item, "object_id", To_String (Mutation.Object_ID));
      Dasyure_JSON.Set_Field (Item, "revision", To_String (Mutation.Revision));
      Dasyure_JSON.Set_Field (Item, "projection_kind", Projection_Name (Mutation.Projection_Type));
      Dasyure_JSON.Set_Field (Item, "deleted", Mutation.Operation = Delete_Operation);
      Dasyure_JSON.Set_Field (Item, "projection", Mutation.Projection);
      Dasyure_JSON.Set_Field (Item, "source_revision", To_String (Mutation.Revision));
      return Item;
   end Make_Item;

   --  What a status says, not what happened to it since (owner,
   --  2026-12-22): a delivery tried again with the same key carries the
   --  counts, the reader's marks and the author's block of its own
   --  moment, none of which tells whether the post changed; nor does
   --  what is worked out from other stored posts -- the quote block and
   --  the account a reply answers -- (owner, 2026-12-23).  A boost's
   --  inner status is read the same way.  Both sides of a comparison
   --  are read this way when compared, so an entry an older build wrote
   --  compares the same.
   function Content_Of (Projection : Dasyure_JSON.Value)
     return Dasyure_JSON.Value
   is
      Kinds : constant array (1 .. 4) of Counter_Delta_Kind :=
        [Dasyure_Local_Delivery_Helpers.Add_Star,
         Dasyure_Local_Delivery_Helpers.Add_Reblog,
         Dasyure_Local_Delivery_Helpers.Add_Reply,
         Dasyure_Local_Delivery_Helpers.Add_Dislike];

      function Strip (Status : Dasyure_JSON.Value)
        return Dasyure_JSON.Value
      is
         Item : Dasyure_JSON.Value := Status;
      begin
         Unset_Field (Item, "favourites_count");
         Unset_Field (Item, "favourited");
         Unset_Field (Item, "reblogs_count");
         Unset_Field (Item, "reblogged");
         Unset_Field (Item, "replies_count");
         Unset_Field (Item, "dislikes_count");
         Unset_Field (Item, "disliked");
         Unset_Field (Item, "bookmarked");
         Unset_Field (Item, "pinned");
         Unset_Field (Item, "reactions");
         Unset_Field (Item, "account");
         --  Worked out from the author's profile as well as the post.
         Unset_Field (Item, "instance_searchable");
         Unset_Field (Item, "quote");
         Unset_Field (Item, "in_reply_to_account_id");
         for Kind of Kinds loop
            Unset_Field
              (Item, Dasyure_Local_Delivery_Helpers.Counter_Array_Name (Kind));
         end loop;
         if Has_Field (Item, "poll")
           and then Kind (Field (Item, "poll")) = Object_Value
         then
            declare
               Poll : Dasyure_JSON.Value := Field (Item, "poll");
               Options : Dasyure_JSON.Value := Create_Array;
            begin
               Unset_Field (Poll, "votes_count");
               Unset_Field (Poll, "voters_count");
               if Has_Field (Poll, "options")
                 and then Kind (Field (Poll, "options")) = Array_Value
               then
                  declare
                     Arr : constant Dasyure_JSON.Value :=
                       Field (Poll, "options");
                  begin
                     for Index in 1 .. Length (Arr) loop
                        Append (Options, Without_Field (Get (Arr, Index), "votes_count"));
                     end loop;
                  end;
                  Set_Field (Poll, "options", Options);
               end if;
               Set_Field (Item, "poll", Poll);
            end;
         end if;
         return Item;
      end Strip;

      Item : Dasyure_JSON.Value := Strip (Projection);
   begin
      if Has_Field (Item, "reblog")
        and then Kind (Field (Item, "reblog")) = Object_Value
      then
         Set_Field (Item, "reblog", Strip (Field (Item, "reblog")));
      end if;
      return Item;
   end Content_Of;

   function Content_Revision (Projection : Dasyure_JSON.Value) return String is
     (Text_Digest (Write (Content_Of (Projection))));

   --  The fields in which two statuses' contents differ, a boost's inner
   --  ones as reblog.<name>: what a conflict log line names.
   function Differing_Fields (Left, Right : Dasyure_JSON.Value) return String is
      L : constant Dasyure_JSON.Value := Content_Of (Left);
      R : constant Dasyure_JSON.Value := Content_Of (Right);
      Names : Unbounded_String;

      procedure Add (Name : String) is
      begin
         if Length (Names) < 512 then
            Append (Names, (if Length (Names) = 0 then "" else ",") & Name);
         end if;
      end Add;

      procedure Compare (A, B : Dasyure_JSON.Value; Prefix : String) is
         procedure Left_Field (Name : String; Data : Dasyure_JSON.Value) is
         begin
            if not Has_Field (B, Name) then
               Add (Prefix & Name);
            elsif Write (Data) /= Write (Field (B, Name)) then
               if Prefix = "" and then Name = "reblog"
                 and then Kind (Data) = Object_Value
                 and then Kind (Field (B, Name)) = Object_Value
               then
                  Compare (Data, Field (B, Name), "reblog.");
               else
                  Add (Prefix & Name);
               end if;
            end if;
         end Left_Field;

         procedure Right_Field (Name : String; Data : Dasyure_JSON.Value) is
            pragma Unreferenced (Data);
         begin
            if not Has_Field (A, Name) then
               Add (Prefix & Name);
            end if;
         end Right_Field;
      begin
         Iterate (A, Left_Field'Access);
         Iterate (B, Right_Field'Access);
      end Compare;
   begin
      Compare (L, R, "");
      return (if Length (Names) = 0 then "none" else To_String (Names));
   end Differing_Fields;

   function Source_Revision (Item : Dasyure_JSON.Value) return String is
     (if Dasyure_JSON.Has_Field (Item, "source_revision")
      then String_Field (Item, "source_revision")
      else String_Field (Item, "revision"));

   --  Merge one counter delta into a status projection.  Members keep their
   --  insertion order, so the result is a deterministic function of the
   --  journal order; a member already present (or already absent) leaves
   --  the projection unchanged and Changed False.
   procedure Merge_Counter
     (Projection : in out Dasyure_JSON.Value;
      Kind       : Counter_Delta_Kind;
      Member     : String;
      Before     : out Natural;
      After      : out Natural;
      Changed    : out Boolean)
   is
      Array_Name : constant String :=
        Dasyure_Local_Delivery_Helpers.Counter_Array_Name (Kind);
      Existing : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Has_Field (Projection, Array_Name)
           and then Dasyure_JSON.Kind
             (Dasyure_JSON.Field (Projection, Array_Name)) =
               Dasyure_JSON.Array_Value
         then Dasyure_JSON.Field (Projection, Array_Name)
         else Dasyure_JSON.Create_Array);
      Rebuilt : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Members : Natural := 0;
      Present : Boolean := False;
      Action  : Dasyure_Local_Delivery_Helpers.Merge_Action;
   begin
      for Index in 1 .. Length (Existing) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Existing, Index);
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
               Members := Members + 1;
               if String'(Dasyure_JSON.Get (Item)) = Member then
                  Present := True;
               end if;
            end if;
         end;
      end loop;
      Before := Members;
      Action := Dasyure_Local_Delivery_Helpers.Decide_Merge
        (Kind, Present,
         Natural'Min
           (Members, Dasyure_Local_Delivery_Helpers.Max_Counter_Members));
      if Action = Dasyure_Local_Delivery_Helpers.Keep_Members then
         After := Members;
         Changed := False;
         return;
      end if;
      for Index in 1 .. Length (Existing) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Existing, Index);
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
              and then
                (Action = Dasyure_Local_Delivery_Helpers.Insert_Member
                 or else String'(Dasyure_JSON.Get (Item)) /= Member)
            then
               Append (Rebuilt, Item);
            end if;
         end;
      end loop;
      if Action = Dasyure_Local_Delivery_Helpers.Insert_Member then
         Append (Rebuilt, Dasyure_JSON.Create (Member));
      end if;
      After := Length (Rebuilt);
      Dasyure_JSON.Set_Field (Projection, Array_Name, Rebuilt);
      Dasyure_JSON.Set_Field
        (Projection,
         Dasyure_Local_Delivery_Helpers.Counter_Count_Name (Kind),
         Integer (After));
      Changed := True;
   end Merge_Counter;

   --  A producer's fresh projection (Create/Update) knows nothing about the
   --  members accumulated by deltas: the entry already in the page is the
   --  truth for them and wins over an absent or empty array.
   procedure Carry_Counters
     (Existing   : Dasyure_JSON.Value;
      Projection : in out Dasyure_JSON.Value)
   is
      Kinds : constant array (1 .. 3) of Counter_Delta_Kind :=
        [Dasyure_Local_Delivery_Helpers.Add_Star,
         Dasyure_Local_Delivery_Helpers.Add_Reblog,
         Dasyure_Local_Delivery_Helpers.Add_Reply];
   begin
      for Kind of Kinds loop
         declare
            Array_Name : constant String :=
              Dasyure_Local_Delivery_Helpers.Counter_Array_Name (Kind);
            Carried : constant Dasyure_JSON.Value :=
              (if Dasyure_JSON.Has_Field (Existing, Array_Name)
                 and then Dasyure_JSON.Kind
                   (Dasyure_JSON.Field (Existing, Array_Name)) =
                     Dasyure_JSON.Array_Value
               then Dasyure_JSON.Field (Existing, Array_Name)
               else Dasyure_JSON.Create_Array);
            Fresh : constant Dasyure_JSON.Value :=
              (if Dasyure_JSON.Has_Field (Projection, Array_Name)
                 and then Dasyure_JSON.Kind
                   (Dasyure_JSON.Field (Projection, Array_Name)) =
                     Dasyure_JSON.Array_Value
               then Dasyure_JSON.Field (Projection, Array_Name)
               else Dasyure_JSON.Create_Array);
         begin
            if Length (Carried) > 0 and then Length (Fresh) = 0 then
               Dasyure_JSON.Set_Field (Projection, Array_Name, Carried);
               Dasyure_JSON.Set_Field
                 (Projection,
                  Dasyure_Local_Delivery_Helpers.Counter_Count_Name (Kind),
                  Integer (Length (Carried)));
            end if;
         end;
      end loop;
   end Carry_Counters;

   --  The page item replacing Existing.  A delta edits Existing in place;
   --  a status upsert carries the members Existing accumulated.  In both
   --  cases "revision" digests the projection as materialized and
   --  "source_revision" keeps the producer's revision for replay checks.
   function Merged_Item
     (Existing : Dasyure_JSON.Value;
      Mutation : Timeline_Mutation;
      Before   : out Natural;
      After    : out Natural;
      Changed  : out Boolean) return Dasyure_JSON.Value
   is
      Item : Dasyure_JSON.Value := Make_Item (Mutation);
      Projection : Dasyure_JSON.Value;
   begin
      Before := 0;
      After := 0;
      Changed := False;
      if Mutation.Counter_Kind /= No_Counter then
         Item := Existing;
         if Boolean_Field (Existing, "deleted") then
            return Item;
         end if;
         Projection := Dasyure_JSON.Field (Existing, "projection");
         Dasyure_Legacy_Fields.Upgrade_Projection (Projection);
         Merge_Counter
           (Projection, Mutation.Counter_Kind,
            To_String (Mutation.Counter_Value), Before, After, Changed);
         if not Changed then
            return Item;
         end if;
         declare
            Text : constant String := Write (Projection);  -- once: size and digest
         begin
            if Text'Length >
              Dasyure_Local_Delivery_Helpers.Max_Projection_Bytes
            then
               Changed := False;
               After := Before;
               return Item;
            end if;
            Dasyure_JSON.Set_Field
              (Item, "mutation_key", To_String (Mutation.Mutation_Key));
            Dasyure_JSON.Set_Field (Item, "projection", Projection);
            Dasyure_JSON.Set_Field (Item, "revision", Text_Digest (Text));
         end;
         Dasyure_JSON.Set_Field
           (Item, "source_revision", Source_Revision (Existing));
         return Item;
      elsif Mutation.Operation = Upsert_Operation
        and then Mutation.Projection_Type = Status_Projection
        and then not Boolean_Field (Existing, "deleted")
        and then String_Field (Existing, "projection_kind") = "status"
      then
         Projection := Mutation.Projection;
         declare
            Stored : Dasyure_JSON.Value :=
              Dasyure_JSON.Field (Existing, "projection");
         begin
            Dasyure_Legacy_Fields.Upgrade_Projection (Stored);
            Carry_Counters (Stored, Projection);
         end;
         declare
            Text : constant String := Write (Projection);  -- once: size and digest
         begin
            if Text'Length <=
              Dasyure_Local_Delivery_Helpers.Max_Projection_Bytes
            then
               Dasyure_JSON.Set_Field (Item, "projection", Projection);
               Dasyure_JSON.Set_Field (Item, "revision", Text_Digest (Text));
            end if;
         end;
      end if;
      return Item;
   end Merged_Item;

   procedure Log_Counter
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Event    : String;
      Reason   : String;
      Before   : Natural;
      After    : Natural;
      Warn     : Boolean := False)
   is
      Extra : constant String :=
        Dasyure_Log.Field ("timeline", Timeline_Name (Target.Timeline))
        & Dasyure_Log.Field ("owner", To_String (Target.Owner))
        & Dasyure_Log.Field
          ("kind",
           Dasyure_Local_Delivery_Helpers.Counter_Name
             (Mutation.Counter_Kind))
        & Dasyure_Log.Field ("entry-id", To_String (Mutation.Entry_ID))
        & Dasyure_Log.Field ("member", To_String (Mutation.Counter_Value))
        & Dasyure_Log.Field ("members-before", Before)
        & Dasyure_Log.Field ("members-after", After)
        & Dasyure_Log.Field ("retry", "false");
      Required : constant String :=
        "timeline,owner,kind,entry-id,member,members-before,members-after,"
        & "retry";
   begin
      if Warn then
         Dasyure_Log.Warn_XULF
           (Context => "local.delivery",
            Event   => Event,
            Reason  => Reason,
            File    => "src/storage/dasyure_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-4b7d2e91-8c35-4f6a-b1e0-93d7a5c2f814",
            Extra   => Extra,
            Required_Fields => Required);
      else
         Dasyure_Log.Info_XULF
           (Context => "local.delivery",
            Event   => Event,
            Reason  => Reason,
            File    => "src/storage/dasyure_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-2f8a6c13-5e47-4d9b-a2c1-7b0e4f9d3a56",
            Extra   => Extra,
            Required_Fields => Required);
      end if;
   end Log_Counter;

   ---------------------------------------------------------------------------
   --  Copies
   ---------------------------------------------------------------------------

   --  How many listings were read, for the purge selftest to count them.
   --  No lock on a timeline read: an atomic cell, and an increment two
   --  threads race on is lost, which the single-threaded test never sees.
   Listings : Natural := 0 with Atomic;

   function Listings_Read return Natural is (Listings);

   function Read_Listing
     (Target       : Delivery_Target;
      Include_Gone : Boolean := True) return Maildir.Listing is
   begin
      Listings := (if Listings = Natural'Last then 0 else Listings + 1);
      return Maildir.Read (Storage_Root (Target), Maildir_Root (Target), Include_Gone);
   end Read_Listing;

   --  The timeline index (doc/timeline-index.md) is prepared on first use.
   --  An index without its clean marker is rebuilt from one listing.
   function Ensure_Index (Target : Delivery_Target) return Boolean is
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
      Status  : Dasyure_Timeline_Index.Prepare_Status;
   begin
      Dasyure_Timeline_Index.Prepare (Storage, Root, Status);
      case Status is
         when Dasyure_Timeline_Index.Prepare_Ready =>
            return True;
         when Dasyure_Timeline_Index.Prepare_Needs_Rebuild =>
            declare
               List : constant Maildir.Listing := Read_Listing (Target);
               Ok   : Boolean;
            begin
               if not List.Complete then
                  return False;
               end if;
               Dasyure_Timeline_Index.Rebuild (Storage, Root, List, Ok);
               return Ok;
            end;
         when Dasyure_Timeline_Index.Prepare_IO_Error =>
            return False;
      end case;
   exception
      when others =>
         return False;
   end Ensure_Index;

   procedure Ensure_Index_And_List
     (Target : Delivery_Target;
      List   : out Maildir.Listing;
      Ready  : out Boolean)
   is
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
      Status  : Dasyure_Timeline_Index.Prepare_Status;
   begin
      List := (others => <>);
      Ready := False;
      Dasyure_Timeline_Index.Prepare (Storage, Root, Status);
      case Status is
         when Dasyure_Timeline_Index.Prepare_Ready =>
            List := Read_Listing (Target);
            Ready := List.Complete;
         when Dasyure_Timeline_Index.Prepare_Needs_Rebuild =>
            List := Read_Listing (Target);
            if not List.Complete then
               return;
            end if;
            declare
               Ok : Boolean;
            begin
               Dasyure_Timeline_Index.Rebuild (Storage, Root, List, Ok);
               Ready := Ok;
            end;
         when Dasyure_Timeline_Index.Prepare_IO_Error =>
            null;
      end case;
   exception
      when others =>
         Ready := False;
   end Ensure_Index_And_List;

   function Rebuild_Index (Target : Delivery_Target) return Boolean is
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
      List    : constant Maildir.Listing := Read_Listing (Target);
      Ok      : Boolean;
   begin
      if not List.Complete then
         return False;
      end if;
      Dasyure_Timeline_Index.Rebuild (Storage, Root, List, Ok);
      return Ok;
   exception
      when others =>
         return False;
   end Rebuild_Index;

   function Name_Of (Item : Dasyure_JSON.Value) return Names.Copy_Name
   is
      Projection : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Field (Item, "projection");
      Is_Notification : constant Boolean :=
        String_Field (Item, "projection_kind") = "notification";
      --  A boost is found by what it boosts.
      Post : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Dasyure_JSON.Field (Projection, "reblog"))
              = Dasyure_JSON.Object_Value
         then Dasyure_JSON.Field (Projection, "reblog")
         else Projection);
      Consent : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Field (Post, "instance_searchable");
   begin
      return Names.Make
        (Arrival    => String_Field (Item, "entry_key"),
         Posted     =>
           Names.Posted_Field (String_Field (Projection, "created_at")),
         Entry_MD5  => Names.MD5 (String_Field (Item, "entry_id")),
         Object_MD5 => Names.MD5 (String_Field (Item, "object_id")),
         Kind       =>
           Names.Kind_Field
             (Is_Notification,
              (if Is_Notification then String_Field (Projection, "type")
               else "")),
         Version    => String_Field (Item, "mutation_key"),
         Search     =>
           (if Is_Notification
              or else Dasyure_JSON.Kind (Consent)
                /= Dasyure_JSON.Boolean_Value
            then Names.No_Search
            elsif Dasyure_JSON.Get (Consent) then Names.Searchable
            else Names.Unsearchable));
   end Name_Of;

   function Later (Left, Right : Unbounded_String) return Boolean is
     (Dasyure_Local_Delivery_Helpers.Order_Key_Is_Later
        (To_String (Left), To_String (Right)));

   --  The newest copy of one entry, by entry md5 or object md5; 0 when
   --  there is none.  Live_First prefers a live copy over a tombstone.
   function Newest
     (List       : Maildir.Listing;
      Entry_MD5  : String := "";
      Object_MD5 : String := "";
      Live_First : Boolean := False) return Natural
   is
      Best : Natural := 0;
   begin
      for Index in 1 .. Natural (List.Copies.Length) loop
         declare
            C : constant Maildir.Copy := List.Copies (Index);
         begin
            if (Entry_MD5 = "" or else To_String (C.Name.Entry_MD5) = Entry_MD5)
              and then (Object_MD5 = ""
                        or else To_String (C.Name.Object_MD5) = Object_MD5)
            then
               if Best = 0 then
                  Best := Index;
               else
                  declare
                     B : constant Maildir.Copy := List.Copies (Best);
                     C_Live : constant Boolean := C.State /= Maildir.Gone_State;
                     B_Live : constant Boolean := B.State /= Maildir.Gone_State;
                  begin
                     if Live_First and then C_Live /= B_Live then
                        if C_Live then
                           Best := Index;
                        end if;
                     elsif Later (C.Name.Version, B.Name.Version) then
                        Best := Index;
                     end if;
                  end;
               end if;
            end if;
         end;
      end loop;
      return Best;
   end Newest;

   --  The newest copy of one entry among indexed copies.  Live_First
   --  prefers a live copy over a tombstone.
   function Newest_In
     (Copies     : Maildir.Copy_Vectors.Vector;
      Live_First : Boolean := False) return Natural
   is
      Best : Natural := 0;
   begin
      for Index in 1 .. Natural (Copies.Length) loop
         declare
            C : constant Maildir.Copy := Copies (Index);
         begin
            if Best = 0 then
               Best := Index;
            else
               declare
                  B : constant Maildir.Copy := Copies (Best);
                  C_Live : constant Boolean := C.State /= Maildir.Gone_State;
                  B_Live : constant Boolean := B.State /= Maildir.Gone_State;
               begin
                  if Live_First and then C_Live /= B_Live then
                     if C_Live then
                        Best := Index;
                     end if;
                  elsif Later (C.Name.Version, B.Name.Version) then
                     Best := Index;
                  end if;
               end;
            end if;
         end;
      end loop;
      return Best;
   end Newest_In;

   function Item_Of
     (Target : Delivery_Target;
      Item   : Maildir.Copy;
      Found  : out Boolean) return Dasyure_JSON.Value
   is
      Text : constant String :=
        Maildir.Content (Storage_Root (Target), Maildir_Root (Target), Item, Found);
   begin
      if not Found then
         return Dasyure_JSON.Create_Null;
      end if;
      declare
         Value : constant Dasyure_JSON.Value := Read (Text);
      begin
         Found := Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value;
         return Value;
      end;
   exception
      when others =>
         Found := False;
         return Dasyure_JSON.Create_Null;
   end Item_Of;

   procedure Log_Store_Failure
     (Target : Delivery_Target; Event, Reason : String; Detail : String := "")
   is
   begin
      Dasyure_Log.Error_XULF
        (Context => "local.delivery",
         Event   => Event,
         Reason  => Reason,
         File    => "src/storage/dasyure_local_delivery.adb",
         Line    => 1,
         Site    => "xulf-5d1e3a8c-7b24-4f96-a0c3-6e92b4d7f158",
         Extra   =>
           Dasyure_Log.Field ("timeline", Timeline_Name (Target.Timeline))
           & Dasyure_Log.Field
             ("owner", (if Target.Owner = "" then "n/a" else To_String (Target.Owner)))
           & Dasyure_Log.Field ("detail", (if Detail = "" then "n/a" else Detail))
           & Dasyure_Log.Field ("retry", "true"),
         Required_Fields => "timeline,owner,detail,retry");
   end Log_Store_Failure;

   --  Write Item as a copy in State, then remove every other copy of the
   --  same entry: the older version it replaces, and any a crash left.
   --  The file is changed first, then the index line is appended; the clean
   --  marker is removed before the change, so a stop in between rebuilds.
   function Settle
     (Target        : Delivery_Target;
      Existing      : Maildir.Copy_Vectors.Vector;
      Item          : Dasyure_JSON.Value;
      State         : Maildir.Copy_State) return Boolean
   is
      Name    : constant Names.Copy_Name := Name_Of (Item);
      File_S  : constant String := (if Name.Valid then Names.Image (Name) else "");
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
      Bucket  : Unbounded_String;
      Ok      : Boolean := False;
      Same_Present : Boolean := False;
   begin
      if not Name.Valid then
         Log_Store_Failure (Target, "copy-not-written", "name-invalid",
                            String_Field (Item, "entry_key"));
         return False;
      end if;
      Dasyure_Timeline_Index.Next_Bucket
        (Storage, Root, State, Bucket, Ok);
      if not Ok then
         Log_Store_Failure (Target, "copy-not-written", "bucket-unavailable",
                            File_S);
         return False;
      end if;
      for C of Existing loop
         if To_String (C.File) = File_S then
            Same_Present := True;
            exit;
         end if;
      end loop;
      Dasyure_Timeline_Index.Begin_Mutation (Storage, Root, Ok);
      if not Ok then
         Log_Store_Failure (Target, "copy-not-written", "marker-not-removed",
                            File_S);
         return False;
      end if;
      if not Same_Present then
         if not Maildir.Place
           (Storage, Root, State, To_String (Bucket), Name, Write (Item))
         then
            Log_Store_Failure (Target, "copy-not-written", "place-failed",
                               File_S);
            return False;
         end if;
         Dasyure_Timeline_Index.Record_Place
           (Storage, Root, State, To_String (Bucket), Name, Ok);
         if not Ok then
            Log_Store_Failure (Target, "copy-not-written", "index-failed",
                               File_S);
            return False;
         end if;
      end if;
      for C of Existing loop
         if C.Name.Entry_MD5 = Name.Entry_MD5
           and then To_String (C.File) /= File_S
         then
            if not Maildir.Remove (Storage, Root, C) then
               Log_Store_Failure (Target, "copy-not-removed", "remove-failed",
                                  To_String (C.File));
               return False;
            end if;
            Dasyure_Timeline_Index.Record_Remove (Storage, Root, C, Ok);
            if not Ok then
               Log_Store_Failure (Target, "copy-not-removed", "index-failed",
                                  To_String (C.File));
               return False;
            end if;
         end if;
      end loop;
      Dasyure_Timeline_Index.Finish_Mutation (Storage, Root, Ok);
      if not Ok then
         Log_Store_Failure (Target, "copy-not-written", "index-finish-failed",
                            File_S);
         return False;
      end if;
      return True;
   exception
      when others =>
         Log_Store_Failure (Target, "copy-not-written", "exception",
                            File_S);
         return False;
   end Settle;

   ---------------------------------------------------------------------------
   --  Apply
   ---------------------------------------------------------------------------

   procedure Apply
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Status   : out Apply_Status)
   is
      Is_Delta : constant Boolean := Mutation.Counter_Kind /= No_Counter;
      Is_Existing : constant Boolean :=
        Mutation.Resolution = Existing_Resolution;
      Is_Object : constant Boolean :=
        Mutation.Resolution = Object_Resolution;
      Lookup_Entry : constant String :=
        (if Is_Object then "" else Names.MD5 (To_String (Mutation.Entry_ID)));
      Object_MD5 : constant String :=
        Names.MD5 (To_String (Mutation.Object_ID));
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
      Copies  : Maildir.Copy_Vectors.Vector;
      Found   : Natural := 0;
      Complete : Boolean := False;
   begin
      if not Is_Valid (Target) then
         Status := Apply_Invalid_Target;
         return;
      elsif not Mutation.Valid
        or else Mutation.Target_Timeline /= Target.Timeline
        or else Mutation.Target_Owner /= Target.Owner
      then
         Status := Apply_Invalid_Mutation;
         return;
      elsif not Ready (Target) then
         Status := Journal_Not_Recovered;
         return;
      end if;
      if not Ensure_Index (Target) then
         Status := Timeline_IO_Error;
         return;
      end if;
      Dasyure_Timeline_Index.Find_Copies
        (Storage, Root, Lookup_Entry,
         (if Is_Object then Object_MD5 else ""), Copies, Complete);
      if not Complete then
         Status := Timeline_IO_Error;
         return;
      end if;
      Found := Newest_In (Copies, Live_First => Is_Object);

      if Found = 0 then
         if Is_Object or else Is_Delta then
            Log_Counter (Target, Mutation, "counter-skipped", "entry-absent", 0, 0);
            Status := Mutation_Stale;
            return;
         elsif Is_Existing then
            --  Maintenance delete of an entry that is not there.
            Status := Mutation_Stale;
            return;
         end if;
         --  One arrival cannot hold two entries.
         declare
            Exists : Boolean;
         begin
            Dasyure_Timeline_Index.Arrival_Exists
              (Storage, Root, To_String (Mutation.Entry_Key), Exists, Complete);
            if not Complete then
               Status := Timeline_IO_Error;
               return;
            end if;
            if Exists then
               Status := Mutation_Conflict;
               return;
            end if;
         end;
         Status :=
           (if Settle
              (Target, Copies, Make_Item (Mutation),
               (if Mutation.Operation = Delete_Operation
                then Maildir.Gone_State else Maildir.New_State))
            then Mutation_Applied else Timeline_IO_Error);
         return;
      end if;

      declare
         Current : constant Maildir.Copy := Copies (Found);
         Was_Gone : constant Boolean := Current.State = Maildir.Gone_State;
         Opened : Boolean;
         Existing : constant Dasyure_JSON.Value :=
           Item_Of (Target, Current, Opened);
         --  A second delivery keeps the arrival of the first.
         Placed : Timeline_Mutation := Mutation;
      begin
         if Mutation.Resolution = Explicit_Resolution
           and then To_String (Current.Name.Object_MD5) /= Object_MD5
         then
            Status := Mutation_Conflict;
            return;
         elsif Is_Delta and then Was_Gone then
            Log_Counter (Target, Mutation, "counter-skipped", "entry-deleted", 0, 0);
            Status := Mutation_Stale;
            return;
         elsif Is_Existing and then Was_Gone then
            Status := Mutation_Stale;
            return;
         elsif not Opened then
            Log_Store_Failure (Target, "copy-not-read", "content-unreadable",
                               To_String (Current.File));
            Status := Timeline_IO_Error;
            return;
         end if;
         Placed.Entry_Key := Current.Name.Arrival;
         if Is_Existing then
            if Dasyure_Local_Delivery_Helpers.Order_Key_Is_Later
              (To_String (Mutation.Mutation_Key),
               To_String (Current.Name.Version))
            then
               Placed.Mutation_Key := Mutation.Mutation_Key;
            else
               declare
                  Successor : constant String :=
                    Dasyure_Local_Delivery_Helpers.Successor_Order_Key
                      (To_String (Current.Name.Version));
               begin
                  if Successor = "" then
                     Status := Mutation_Conflict;
                     return;
                  end if;
                  Placed.Mutation_Key := To_Unbounded_String (Successor);
               end;
            end if;
         end if;
         if Mutation.Resolution /= Explicit_Resolution then
            declare
               Stored_Entry  : constant String := String_Field (Existing, "entry_id");
               Stored_Object : constant String := String_Field (Existing, "object_id");
            begin
               if Is_Object and then Stored_Entry /= "" then
                  Placed.Entry_ID := To_Unbounded_String (Stored_Entry);
               end if;
               if Stored_Object /= "" then
                  Placed.Object_ID := To_Unbounded_String (Stored_Object);
               end if;
            end;
         end if;

         declare
            --  Only a status delivered again under the same key is
            --  compared by its content: a delta never reads revisions,
            --  and other keys are decided by order alone.
            By_Content : constant Boolean :=
              not Is_Delta and then not Was_Gone
              and then Placed.Operation = Upsert_Operation
              and then Placed.Projection_Type = Status_Projection
              and then To_String (Current.Name.Version) =
                To_String (Placed.Mutation_Key)
              and then Has_Field (Existing, "projection");
            Existing_Revision : constant String :=
              (if Was_Gone then ""
               elsif By_Content
               then Content_Revision (Field (Existing, "projection"))
               else Source_Revision (Existing));
            Decision : constant
              Dasyure_Local_Delivery_Helpers.Mutation_Decision :=
                Dasyure_Local_Delivery_Helpers.Decide_Mutation
                  (Existing           => True,
                   Existing_Operation =>
                     (if Was_Gone then Delete_Operation else Upsert_Operation),
                   Existing_Key       => To_String (Current.Name.Version),
                   Existing_Revision  => Existing_Revision,
                   Incoming_Operation => Placed.Operation,
                   Incoming_Key       => To_String (Placed.Mutation_Key),
                   Incoming_Revision  =>
                     (if Is_Delta then Existing_Revision
                      elsif By_Content
                      then Content_Revision (Placed.Projection)
                      else To_String (Placed.Revision)));
         begin
            case Decision is
               when Dasyure_Local_Delivery_Helpers.Acknowledge_Replay =>
                  Status := Mutation_Replayed;
               when Dasyure_Local_Delivery_Helpers.Acknowledge_Stale =>
                  Status := Mutation_Stale;
               when Dasyure_Local_Delivery_Helpers.Reject_Conflict =>
                  --  The same status under the same key saying other
                  --  things: which fields, for the quarantine that follows.
                  if By_Content then
                     Dasyure_Log.Warn_XULF
                       (Context => "local.delivery",
                        Event   => "conflict",
                        Reason  => "content-differs",
                        File    => "src/storage/dasyure_local_delivery.adb",
                        Line    => 1,
                        Site    => "xulf-2f7c9e14-6a3b-4d85-b0e1-9c4d7a2f6e38",
                        Extra   =>
                          Dasyure_Log.Field
                            ("timeline", Timeline_Name (Target.Timeline))
                          & Dasyure_Log.Field
                            ("owner", (if Target.Owner = "" then "n/a"
                                       else To_String (Target.Owner)))
                          & Dasyure_Log.Field
                            ("entry-id", To_String (Placed.Entry_ID))
                          & Dasyure_Log.Field
                            ("mutation-key", To_String (Placed.Mutation_Key))
                          & Dasyure_Log.Field
                            ("fields",
                             Differing_Fields
                               (Field (Existing, "projection"),
                                Placed.Projection)),
                        Required_Fields =>
                          "timeline,owner,entry-id,mutation-key,fields");
                  end if;
                  Status := Mutation_Conflict;
               when Dasyure_Local_Delivery_Helpers.Apply_Mutation =>
                  if Placed.Operation = Delete_Operation then
                     Status :=
                       (if Settle (Target, Copies, Make_Item (Placed),
                                   Maildir.Gone_State)
                        then Mutation_Applied else Timeline_IO_Error);
                  else
                     declare
                        Before, After : Natural;
                        Changed : Boolean;
                        Replacement : constant Dasyure_JSON.Value :=
                          Merged_Item (Existing, Placed, Before, After, Changed);
                     begin
                        if Is_Delta and then not Changed then
                           Status := Mutation_Applied;
                        elsif Settle
                          (Target, Copies, Replacement,
                           (if Was_Gone then Maildir.New_State
                            else Current.State))
                        then
                           Status := Mutation_Applied;
                           if Is_Delta then
                              Log_Counter
                                (Target, Placed, "counter-applied",
                                 Dasyure_Local_Delivery_Helpers.Counter_Name
                                   (Placed.Counter_Kind),
                                 Before, After);
                           end if;
                        else
                           Status := Timeline_IO_Error;
                        end if;
                     end;
                  end if;
            end case;
         end;
      end;
   exception
      when Error : others =>
         Status := Timeline_IO_Error;
         Log_Store_Failure
           (Target, "apply-failed", "exception",
            Ada.Exceptions.Exception_Name (Error));
   end Apply;

   ---------------------------------------------------------------------------
   --  Reading
   ---------------------------------------------------------------------------

   type Index_Array is array (Positive range <>) of Positive;

   --  The newest live copy of each entry in List, newest arrival first.
   function Live_Order (List : Maildir.Listing) return Index_Array is
      package Best_Maps is new Ada.Containers.Indefinite_Hashed_Maps
        (Key_Type => String, Element_Type => Positive,
         Hash => Ada.Strings.Hash, Equivalent_Keys => "=");
      Best : Best_Maps.Map;
   begin
      for Index in 1 .. Natural (List.Copies.Length) loop
         declare
            C   : constant Maildir.Copy := List.Copies (Index);
            Key : constant String := To_String (C.Name.Entry_MD5);
         begin
            if C.State /= Maildir.Gone_State then
               if not Best.Contains (Key) then
                  Best.Insert (Key, Index);
               elsif Later (C.Name.Version, List.Copies (Best (Key)).Name.Version)
               then
                  Best.Replace (Key, Index);
               end if;
            end if;
         end;
      end loop;
      declare
         Result : Index_Array (1 .. Natural (Best.Length));
         Next   : Natural := 0;
         function Before (Left, Right : Positive) return Boolean is
           (List.Copies (Left).Name.Arrival > List.Copies (Right).Name.Arrival);
         procedure Sort is new Ada.Containers.Generic_Array_Sort
           (Index_Type => Positive, Element_Type => Positive,
            Array_Type => Index_Array, "<" => Before);
      begin
         for Position of Best loop
            Next := Next + 1;
            Result (Next) := Position;
         end loop;
         Sort (Result);
         return Result;
      end;
   end Live_Order;

   --  Notifications a client cleared are in cur/ and not shown.
   function Shown (Target : Delivery_Target; Item : Maildir.Copy) return Boolean is
     (Target.Timeline /= Notifications_Timeline
      or else Item.State = Maildir.New_State);

   procedure Read_Window
     (Target      : Delivery_Target;
      Cursor      : Timeline_Cursor;
      Limit       : Positive;
      Items       : out Dasyure_JSON.Value;
      Next_Cursor : out Timeline_Cursor;
      Has_More    : out Boolean;
      ETag        : out Unbounded_String;
      Generation  : out Natural;
      Status      : out Window_Status)
   is
      Once : Timeline_Names;
   begin
      Read_Window
        (Target, Once, Cursor, Limit, Items, Next_Cursor, Has_More, ETag,
         Generation, Status);
   end Read_Window;

   procedure Read_Window
     (Target      : Delivery_Target;
      Names       : in out Timeline_Names;
      Cursor      : Timeline_Cursor;
      Limit       : Positive;
      Items       : out Dasyure_JSON.Value;
      Next_Cursor : out Timeline_Cursor;
      Has_More    : out Boolean;
      ETag        : out Unbounded_String;
      Generation  : out Natural;
      Status      : out Window_Status)
   is
      Before   : constant String := To_String (Cursor.Before_Key);
      Material : Unbounded_String;
      Last_Key : Unbounded_String;
   begin
      Items := Dasyure_JSON.Create_Array;
      Next_Cursor := Null_Cursor;
      Has_More := False;
      ETag := Null_Unbounded_String;
      Generation := 0;
      if not Is_Valid (Target) then
         Status := Window_Invalid_Target;
         return;
      elsif not Cursor.Valid
        or else Cursor.Target_Timeline /= Target.Timeline
        or else Cursor.Target_Owner /= Target.Owner
        or else not Dasyure_Local_Delivery_Helpers.Valid_Cursor_Shape
          (Cursor.Target_Timeline, To_String (Cursor.Target_Owner), Before,
           To_String (Cursor.Page_Hint))
      then
         Status := Window_Invalid_Cursor;
         return;
      elsif not Dasyure_Local_Delivery_Helpers.Valid_Window_Limit (Limit)
      then
         Status := Window_Invalid_Limit;
         return;
      end if;

      if Names.Target /= Target then
         Names.Target := (others => <>);
         Names.List := Read_Listing (Target, Include_Gone => False);
         if not Names.List.Complete then
            Status := Window_IO_Error;
            return;
         end if;
         Names.Order.Clear;
         for Position of Live_Order (Names.List) loop
            Names.Order.Append (Position);
         end loop;
         Names.Target := Target;
      end if;
      Material := To_Unbounded_String
        (Timeline_Name (Target.Timeline) & ASCII.NUL & To_String (Target.Owner)
         & ASCII.NUL & Before & ASCII.NUL & Positive'Image (Limit));
      Generation := Natural (Names.Order.Length);
      for Position of Names.Order loop
         declare
            C : constant Maildir.Copy := Names.List.Copies (Position);
            Key : constant String := To_String (C.Name.Arrival);
         begin
            if Shown (Target, C) and then (Before = "" or else Key < Before)
            then
               if Length (Items) = Limit then
                  Has_More := True;
                  exit;
               end if;
               declare
                  Opened : Boolean;
                  Item : constant Dasyure_JSON.Value :=
                    Item_Of (Target, C, Opened);
               begin
                  --  A copy replaced since the names were read has a
                  --  newer version, which the next read shows.
                  if Opened then
                     Append (Items, Dasyure_JSON.Field (Item, "projection"));
                     Append (Material, ASCII.NUL & To_String (C.File));
                     Last_Key := To_Unbounded_String (Key);
                  end if;
               end;
            end if;
         end;
      end loop;
      if Has_More then
         Next_Cursor :=
           (Target_Timeline => Target.Timeline,
            Target_Owner    => Target.Owner,
            Before_Key      => Last_Key,
            Page_Hint       => Null_Unbounded_String,
            Valid           => True);
      end if;
      ETag := To_Unbounded_String
        ('"' & GNAT.SHA256.Digest (To_String (Material)) & '"');
      Status :=
        (if Length (Items) = 0 and then not Has_More
         then Window_Empty else Window_Read);
   exception
      when others =>
         Items := Dasyure_JSON.Create_Array;
         Has_More := False;
         Status := Window_IO_Error;
   end Read_Window;

   procedure Find_Notification
     (Target          : Delivery_Target;
      Notification_ID : String;
      Identity        : out Unbounded_String;
      Status          : out Window_Status)
   is
      List : Maildir.Listing;
   begin
      Identity := Null_Unbounded_String;
      if not Is_Valid (Target)
        or else Target.Timeline /= Notifications_Timeline
      then
         Status := Window_Invalid_Target;
         return;
      end if;
      List := Read_Listing (Target, Include_Gone => False);
      if not List.Complete then
         Status := Window_IO_Error;
         return;
      end if;
      for Position of Live_Order (List) loop
         declare
            Opened : Boolean;
            Item : constant Dasyure_JSON.Value :=
              Item_Of (Target, List.Copies (Position), Opened);
         begin
            if Opened
              and then String_Field
                (Dasyure_JSON.Field (Item, "projection"), "id")
                = Notification_ID
            then
               Identity := To_Unbounded_String (String_Field (Item, "entry_id"));
               Status := Window_Read;
               return;
            end if;
         end;
      end loop;
      Status := Window_Empty;
   exception
      when others =>
         Identity := Null_Unbounded_String;
         Status := Window_IO_Error;
   end Find_Notification;

   procedure Copies_Where
     (Target   : Delivery_Target;
      Holds    : not null access function
        (Projection : Dasyure_JSON.Value) return Boolean;
      Found    : out Dasyure_JSON.Value;
      Complete : out Boolean;
      Needle   : String := "")
   is
      Root : constant String := Maildir_Root (Target);
      List : constant Dasyure_Maildir.Listing :=
        Dasyure_Maildir.Read
          (Storage_Root (Target), Root, Include_Gone => False);
   begin
      Found := Create_Array;
      Complete := List.Complete;
      for Item of List.Copies loop
         declare
            Present : Boolean;
            Text    : constant String :=
              Dasyure_Maildir.Content
                (Storage_Root (Target), Root, Item, Present);
         begin
            if Present
              and then (Needle = ""
                        or else Ada.Strings.Fixed.Index (Text, Needle) > 0)
            then
               declare
                  Data : constant Value := Read (Text);
                  One  : Value := Create_Object;
               begin
                  if Holds (Object_Field (Data, "projection")) then
                     Set_Field (One, "entry_key", String_Field (Data, "entry_key"));
                     Set_Field (One, "entry_id", String_Field (Data, "entry_id"));
                     Set_Field (One, "object_id", String_Field (Data, "object_id"));
                     Set_Field
                       (One, "projection_kind",
                        String_Field (Data, "projection_kind"));
                     Append (Found, One);
                  end if;
               end;
            end if;
         exception
            when others =>
               Complete := False;
         end;
      end loop;
   exception
      when others =>
         Complete := False;
   end Copies_Where;

   procedure Clear_Notifications
     (Target : Delivery_Target;
      Status : out Notification_Clear_Status)
   is
      List  : Maildir.Listing;
      Ready : Boolean;
      Moved : Natural := 0;
      Ok    : Boolean := False;
      Changed : Boolean := False;
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
   begin
      if not Is_Valid (Target)
        or else Target.Timeline /= Notifications_Timeline
      then
         Status := Clear_Invalid_Target;
         return;
      end if;
      Ensure_Index_And_List (Target, List, Ready);
      if not Ready then
         Status := Clear_IO_Error;
         return;
      elsif List.Copies.Is_Empty then
         Status := Notifications_Empty;
         return;
      end if;
      for C of List.Copies loop
         if C.State = Maildir.New_State then
            if not Changed then
               Dasyure_Timeline_Index.Begin_Mutation (Storage, Root, Ok);
               if not Ok then
                  Status := Clear_IO_Error;
                  return;
               end if;
               Changed := True;
            end if;
            if not Maildir.Move (Storage, Root, C, Maildir.Cur_State) then
               Status := Clear_IO_Error;
               return;
            end if;
            Dasyure_Timeline_Index.Record_Move
              (Storage, Root, C, Maildir.Cur_State, To_String (C.Bucket), Ok);
            if not Ok then
               Status := Clear_IO_Error;
               return;
            end if;
            Moved := Moved + 1;
         end if;
      end loop;
      if Changed then
         Dasyure_Timeline_Index.Finish_Mutation (Storage, Root, Ok);
         if not Ok then
            Status := Clear_IO_Error;
            return;
         end if;
      end if;
      Status :=
        (if Moved = 0 then Notifications_Already_Clear else Notifications_Cleared);
   exception
      when others =>
         Status := Clear_IO_Error;
   end Clear_Notifications;

   ---------------------------------------------------------------------------
   --  Lookups
   ---------------------------------------------------------------------------

   procedure Recover_Journal
     (Target       : Delivery_Target;
      Record_Count : out Natural;
      Status       : out Journal_Recovery_Status)
   is
   begin
      Record_Count := 0;
      if not Is_Valid (Target) then
         Status := Journal_Recovery_Invalid_Target;
      elsif not Ready (Target) then
         Status := Journal_Recovery_IO_Error;
      else
         Status := Journal_Recovery_Ready;
      end if;
   end Recover_Journal;

   --  The worker of a timeline replaces a copy by placing the new
   --  version and then removing the old one, so a reader that listed
   --  before the removal may find the name it read already gone.  It
   --  lists again, as a Maildir reader does; past these attempts the
   --  copy is unreadable for real.
   Listing_Attempts : constant := 3;

   function Entry_Exists_Without_Index
     (Target   : Delivery_Target;
      Identity : String) return Boolean
   is
      List : Maildir.Listing;
   begin
      if not Is_Valid (Target)
        or else Identity = ""
        or else Identity'Length >
          Dasyure_Local_Delivery_Helpers.Max_Identity_Bytes
        or else not Ready (Target)
      then
         return False;
      end if;
      List := Read_Listing (Target);
      if not List.Complete then
         return False;
      end if;
      declare
         Digest : constant String := Names.MD5 (Identity);
      begin
         for C of List.Copies loop
            if To_String (C.Name.Entry_MD5) = Digest
              and then To_String (C.Name.Object_MD5) = Digest
            then
               return True;
            end if;
         end loop;
      end;
      return False;
   exception
      when others =>
         return False;
   end Entry_Exists_Without_Index;

   --  The copy Entry_ID or, without one, Object_ID names, looked up in
   --  the timeline index.  Status is set unless found.
   procedure Locate
     (Target     : Delivery_Target;
      Entry_ID   : String;
      Object_ID  : String;
      Found_Copy : out Maildir.Copy;
      Found      : out Boolean;
      Status     : out Entry_Key_Lookup_Status)
   is
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
      Copies  : Maildir.Copy_Vectors.Vector;
      Complete : Boolean := False;
      Position : Natural := 0;
   begin
      Found := False;
      Found_Copy := (State  => Maildir.New_State,
                     Bucket => Null_Unbounded_String,
                     File   => Null_Unbounded_String,
                     Name   => Names.Parse (""));
      if not Is_Valid (Target) then
         Status := Entry_Key_Invalid_Target;
         return;
      elsif (Entry_ID = "" and then Object_ID = "")
        or else Entry_ID'Length >
          Dasyure_Local_Delivery_Helpers.Max_Identity_Bytes
        or else Object_ID'Length >
          Dasyure_Local_Delivery_Helpers.Max_Identity_Bytes
      then
         Status := Entry_Key_Invalid_Identity;
         return;
      elsif not Ready (Target) then
         Status := Entry_Key_Journal_Not_Recovered;
         return;
      elsif not Ensure_Index (Target) then
         Status := Entry_Key_Journal_IO_Error;
         return;
      end if;
      if Entry_ID /= "" then
         Dasyure_Timeline_Index.Find_Copies
           (Storage, Root,
            Entry_MD5  => Names.MD5 (Entry_ID),
            Object_MD5 => "",
            Copies     => Copies,
            Complete   => Complete);
         if not Complete then
            Status := Entry_Key_Journal_IO_Error;
            return;
         end if;
         Position := Newest_In (Copies);
         if Position /= 0 and then Object_ID /= ""
           and then To_String (Copies (Position).Name.Object_MD5)
             /= Names.MD5 (Object_ID)
         then
            Status := Entry_Key_Identity_Mismatch;
            return;
         end if;
      else
         Dasyure_Timeline_Index.Find_Copies
           (Storage, Root,
            Entry_MD5  => "",
            Object_MD5 => Names.MD5 (Object_ID),
            Copies     => Copies,
            Complete   => Complete);
         if not Complete then
            Status := Entry_Key_Journal_IO_Error;
            return;
         end if;
         Position := Newest_In (Copies, Live_First => True);
      end if;
      if Position /= 0 then
         Found := True;
         Found_Copy := Copies (Position);
      end if;
      Status := (if Found then Entry_Key_Found else Entry_Key_Not_Found);
   exception
      when others =>
         Found := False;
         Status := Entry_Key_Journal_IO_Error;
   end Locate;

   --  The same answer Locate and Find_Entry_State give for each object of
   --  the listing: a copy is found by its object's MD5, a live one first,
   --  and only a live one is an upsert.  A name whose object MD5 is not
   --  32 lowercase hex digits, as GNAT.MD5 writes them, matches no
   --  identity's MD5 there, and none here.
   procedure Collect_Live_Objects
     (Target   : Delivery_Target;
      Into     : in out Dasyure_Object_Keys.Key_Vectors.Vector;
      Complete : out Boolean)
   is
      List : Maildir.Listing;
      Key  : Dasyure_Object_Keys.Object_Key;
   begin
      Complete := False;
      if not Is_Valid (Target) or else not Ready (Target) then
         return;
      end if;
      List := Read_Listing (Target);
      if not List.Complete then
         return;
      end if;
      for C of List.Copies loop
         if C.State /= Maildir.Gone_State
           and then Dasyure_Object_Keys.From_Hex
             (To_String (C.Name.Object_MD5), Key)
         then
            Into.Append (Key);
         end if;
      end loop;
      Complete := True;
   exception
      when others =>
         Complete := False;
   end Collect_Live_Objects;

   procedure Find_Entry_Key
     (Target       : Delivery_Target;
      Entry_ID     : String;
      Object_ID    : String;
      Entry_Key    : out Unbounded_String;
      Bound_Object : out Unbounded_String;
      Status       : out Entry_Key_Lookup_Status)
   is
      C      : Maildir.Copy;
      Found  : Boolean;
   begin
      Entry_Key := Null_Unbounded_String;
      Bound_Object := Null_Unbounded_String;
      for Attempt in 1 .. Listing_Attempts loop
         Locate (Target, Entry_ID, Object_ID, C, Found, Status);
         exit when Status /= Entry_Key_Found
           and then Status /= Entry_Key_Journal_IO_Error;
         if Status = Entry_Key_Found and then Found then
            declare
               Opened : Boolean;
               Item : constant Dasyure_JSON.Value := Item_Of (Target, C, Opened);
            begin
               if Opened then
                  Entry_Key := C.Name.Arrival;
                  Bound_Object := To_Unbounded_String (String_Field (Item, "object_id"));
                  return;
               end if;
               Status := Entry_Key_Journal_IO_Error;
            end;
         end if;
      end loop;
   end Find_Entry_Key;

   procedure Find_Entry_Key
     (Target    : Delivery_Target;
      Entry_ID  : String;
      Object_ID : String;
      Entry_Key : out Unbounded_String;
      Status    : out Entry_Key_Lookup_Status)
   is
      C     : Maildir.Copy;
      Found : Boolean;
   begin
      Entry_Key := Null_Unbounded_String;
      Locate (Target, Entry_ID, Object_ID, C, Found, Status);
      if Status = Entry_Key_Found and then Found then
         Entry_Key := C.Name.Arrival;
      end if;
   end Find_Entry_Key;

   --  A second delivery of an entry keeps the arrival of the first; one
   --  never seen takes the suggested key.  Nothing is written: the copy
   --  itself, once applied, is the reservation.
   procedure Reserve_Entry_Key
     (Target        : Delivery_Target;
      Entry_ID      : String;
      Object_ID     : String;
      Suggested_Key : String;
      Entry_Key     : out Unbounded_String;
      Status        : out Entry_Key_Reservation_Status)
   is
      C      : Maildir.Copy;
      Found  : Boolean;
      Lookup : Entry_Key_Lookup_Status;
   begin
      Entry_Key := Null_Unbounded_String;
      if Entry_ID = "" or else Object_ID = ""
        or else not Dasyure_Local_Delivery_Helpers.Valid_Order_Key
          (Suggested_Key)
      then
         Status := Entry_Key_Reservation_Invalid_Identity;
         return;
      end if;
      Locate (Target, Entry_ID, "", C, Found, Lookup);
      case Lookup is
         when Entry_Key_Found =>
            if not Found
              or else To_String (C.Name.Object_MD5) /= Names.MD5 (Object_ID)
            then
               Status := Entry_Key_Reservation_Invalid_Identity;
            else
               Entry_Key := C.Name.Arrival;
               Status := Entry_Key_Reservation_Reused;
            end if;
         when Entry_Key_Not_Found =>
            Entry_Key := To_Unbounded_String (Suggested_Key);
            Status := Entry_Key_Reserved;
         when Entry_Key_Invalid_Target =>
            Status := Entry_Key_Reservation_Invalid_Target;
         when Entry_Key_Invalid_Identity | Entry_Key_Identity_Mismatch =>
            Status := Entry_Key_Reservation_Invalid_Identity;
         when Entry_Key_Journal_Not_Recovered =>
            Status := Entry_Key_Reservation_Journal_Not_Recovered;
         when Entry_Key_Journal_Corrupt =>
            Status := Entry_Key_Reservation_Corrupt;
         when Entry_Key_Journal_IO_Error =>
            Status := Entry_Key_Reservation_IO_Error;
      end case;
   end Reserve_Entry_Key;

   procedure Find_Entry_State
     (Target            : Delivery_Target;
      Entry_ID          : String;
      Object_ID         : String;
      Entry_Key         : out Unbounded_String;
      Last_Mutation_Key : out Unbounded_String;
      Status            : out Entry_Key_Lookup_Status)
   is
      Last_Operation : Mutation_Operation;
   begin
      Find_Entry_State
        (Target, Entry_ID, Object_ID, Entry_Key, Last_Mutation_Key,
         Last_Operation, Status);
   end Find_Entry_State;

   procedure Find_Entry_State
     (Target            : Delivery_Target;
      Entry_ID          : String;
      Object_ID         : String;
      Entry_Key         : out Unbounded_String;
      Last_Mutation_Key : out Unbounded_String;
      Last_Operation    : out Mutation_Operation;
      Status            : out Entry_Key_Lookup_Status)
   is
      C     : Maildir.Copy;
      Found : Boolean;
   begin
      Entry_Key := Null_Unbounded_String;
      Last_Mutation_Key := Null_Unbounded_String;
      Last_Operation := Delete_Operation;
      Locate (Target, Entry_ID, Object_ID, C, Found, Status);
      if Status = Entry_Key_Found and then Found then
         Entry_Key := C.Name.Arrival;
         Last_Mutation_Key := C.Name.Version;
         Last_Operation :=
           (if C.State = Maildir.Gone_State
            then Delete_Operation else Upsert_Operation);
      end if;
   end Find_Entry_State;

   procedure Find_Entry_Identity
     (Target    : Delivery_Target;
      Object_ID : String;
      Entry_ID  : out Unbounded_String;
      Entry_Key : out Unbounded_String;
      Live      : out Boolean;
      Status    : out Entry_Key_Lookup_Status)
   is
      C     : Maildir.Copy;
      Found : Boolean;
   begin
      Entry_ID := Null_Unbounded_String;
      Entry_Key := Null_Unbounded_String;
      Live := False;
      if Object_ID'Length not in
        1 .. Dasyure_Local_Delivery_Helpers.Max_Identity_Bytes
      then
         Status :=
           (if Is_Valid (Target) then Entry_Key_Invalid_Identity
            else Entry_Key_Invalid_Target);
         return;
      end if;
      for Attempt in 1 .. Listing_Attempts loop
         Locate (Target, "", Object_ID, C, Found, Status);
         exit when Status /= Entry_Key_Found
           and then Status /= Entry_Key_Journal_IO_Error;
         if Status = Entry_Key_Found and then Found then
            declare
               Opened : Boolean;
               Item : constant Dasyure_JSON.Value := Item_Of (Target, C, Opened);
            begin
               if Opened then
                  Entry_ID := To_Unbounded_String (String_Field (Item, "entry_id"));
                  Entry_Key := C.Name.Arrival;
                  Live := C.State /= Maildir.Gone_State;
                  return;
               end if;
               Status := Entry_Key_Journal_IO_Error;
            end;
         end if;
      end loop;
   end Find_Entry_Identity;

   procedure Live_Count
     (Target : Delivery_Target;
      Count  : out Natural;
      Status : out Live_Count_Status)
   is
      List : Maildir.Listing;
   begin
      Count := 0;
      if not Is_Valid (Target) then
         Status := Live_Count_Invalid_Target;
         return;
      elsif not Ready (Target) then
         Status := Live_Count_Journal_Not_Recovered;
         return;
      end if;
      List := Read_Listing (Target, Include_Gone => False);
      if not List.Complete then
         Status := Live_Count_Journal_IO_Error;
         return;
      end if;
      Count := Live_Order (List)'Length;
      Status := Live_Count_Read;
   exception
      when others =>
         Count := 0;
         Status := Live_Count_Journal_IO_Error;
   end Live_Count;

   function Live_Names
     (Target   : Delivery_Target;
      Complete : out Boolean) return Live_Name_Array
   is
      List : Maildir.Listing;
   begin
      Complete := False;
      if not Is_Valid (Target) or else not Ready (Target) then
         return [];
      end if;
      List := Read_Listing (Target, Include_Gone => False);
      if not List.Complete then
         return [];
      end if;
      declare
         Order  : constant Index_Array := Live_Order (List);
         Result : Live_Name_Array (1 .. Order'Length);
      begin
         for Index in Order'Range loop
            Result (Index - Order'First + 1) :=
              (Arrival    => List.Copies (Order (Index)).Name.Arrival,
               Object_MD5 => List.Copies (Order (Index)).Name.Object_MD5,
               Search     => List.Copies (Order (Index)).Name.Search);
         end loop;
         Complete := True;
         return Result;
      end;
   exception
      when others =>
         Complete := False;
         return [];
   end Live_Names;

   procedure Scan_Expired
     (Target   : Delivery_Target;
      Cutoff   : Ada.Calendar.Time;
      Process  : not null access procedure (Entry_ID, Object_ID : String);
      Complete : out Boolean)
   is
      List : Maildir.Listing;
      Index_Ready : Boolean;
      Storage : constant String := Storage_Root (Target);
      Root    : constant String := Maildir_Root (Target);
      Started : Boolean := False;
      Ok      : Boolean := False;
      Tombstone_Cutoff : constant Ada.Calendar.Time :=
        Ada.Calendar.Clock - Duration (Tombstone_Days * 86_400);
   begin
      Complete := False;
      if not Is_Valid (Target) or else not Ready (Target) then
         return;
      end if;
      Ensure_Index_And_List (Target, List, Index_Ready);
      if not Index_Ready then
         return;
      end if;
      Complete := True;
      for Position of Live_Order (List) loop
         declare
            C : constant Maildir.Copy := List.Copies (Position);
            Known : Boolean;
            Since : constant Ada.Calendar.Time :=
              Names.Reference_Time (C.Name, Known);
         begin
            if Known and then Since < Cutoff then
               declare
                  Opened : Boolean;
                  Item : constant Dasyure_JSON.Value :=
                    Item_Of (Target, C, Opened);
               begin
                  if Opened then
                     --  Both: a notification's entry is the activity,
                     --  its object may be the post, and only the pair
                     --  names the copy a delete must reach.
                     Process (String_Field (Item, "entry_id"),
                              String_Field (Item, "object_id"));
                  else
                     Complete := False;
                  end if;
               end;
            end if;
         end;
      end loop;
      --  A tombstone stops a late delivery from bringing a post back; a
      --  week after the delete there is none left to stop.
      for C of List.Copies loop
         if C.State = Maildir.Gone_State then
            declare
               Version : constant Names.Copy_Name :=
                 Names.Make
                   (To_String (C.Name.Version), "0",
                    To_String (C.Name.Entry_MD5), To_String (C.Name.Object_MD5),
                    To_String (C.Name.Kind), To_String (C.Name.Version));
               Known : Boolean;
               Deleted : constant Ada.Calendar.Time :=
                 Names.Reference_Time (Version, Known);
            begin
               if Known and then Deleted < Tombstone_Cutoff then
                  if not Started then
                     Dasyure_Timeline_Index.Begin_Mutation (Storage, Root, Ok);
                     if not Ok then
                        Complete := False;
                        return;
                     end if;
                     Started := True;
                  end if;
                  if not Maildir.Remove (Storage, Root, C) then
                     Complete := False;
                  else
                     Dasyure_Timeline_Index.Record_Remove (Storage, Root, C, Ok);
                     if not Ok then
                        Complete := False;
                        return;
                     end if;
                  end if;
               end if;
            end;
         end if;
      end loop;
      if Started then
         Dasyure_Timeline_Index.Finish_Mutation (Storage, Root, Ok);
         if not Ok then
            Complete := False;
         end if;
      end if;
   exception
      when others =>
         Complete := False;
   end Scan_Expired;

   ---------------------------------------------------------------------------
   --  Migration from the earlier store
   ---------------------------------------------------------------------------

   procedure Log_Migration
     (Target : Delivery_Target; Event, Reason : String;
      Copies : Natural; Error : Boolean := False)
   is
      Extra : constant String :=
        Dasyure_Log.Field ("timeline", Timeline_Name (Target.Timeline))
        & Dasyure_Log.Field
          ("owner", (if Target.Owner = "" then "n/a" else To_String (Target.Owner)))
        & Dasyure_Log.Field ("copies", Copies)
        & Dasyure_Log.Field ("retry", (if Error then "true" else "false"));
   begin
      if Error then
         Dasyure_Log.Error_XULF
           (Context => "local.delivery.migration", Event => Event,
            Reason => Reason, File => "src/storage/dasyure_local_delivery.adb",
            Line => 1, Site => "xulf-8a4c2e6f-1b93-4d07-b5e8-2f6a9c3d7e41",
            Extra => Extra, Required_Fields => "timeline,owner,copies,retry");
      else
         Dasyure_Log.Info_XULF
           (Context => "local.delivery.migration", Event => Event,
            Reason => Reason, File => "src/storage/dasyure_local_delivery.adb",
            Line => 1, Site => "xulf-3e7b9d1a-6c42-4f85-a0d3-8b5e2f9c4a16",
            Extra => Extra, Required_Fields => "timeline,owner,copies,retry");
      end if;
   end Log_Migration;

   --  The earlier store of a timeline whose Maildir is ready: its four
   --  folders, then their parents once nothing else is in them.  From here
   --  a build before 1.3.0 would find no store.  False when a folder could
   --  not be removed; the next start-up tries again.
   function Retire_Legacy (Target : Delivery_Target) return Boolean is
      Root : constant String := Storage_Root (Target);
      Removed : Boolean := True;

      procedure Retire (Store : String) is
         Parent : constant String := Ada.Directories.Compose (Root, Store);
         Folder : constant String :=
           Ada.Directories.Compose (Parent, Timeline_Name (Target.Timeline));
      begin
         case Dasyure_FS.Probe_Path_Under (Root, Folder) is
            when Dasyure_FS.Probe_Missing =>
               null;
            when Dasyure_FS.Probe_Indeterminate =>
               Removed := False;
            when Dasyure_FS.Probe_Present =>
               Dasyure_FS.Delete_Tree (Folder);
               if Dasyure_FS.Probe_Path_Under (Root, Folder)
                 /= Dasyure_FS.Probe_Missing
               then
                  Removed := False;
                  return;
               end if;
         end case;
         --  The parent holds the other timelines until they are retired.
         begin
            Dasyure_FS.Delete_Directory (Parent);
         exception
            when others =>
               null;
         end;
      exception
         when others =>
            Removed := False;
      end Retire;
   begin
      if not Legacy_Present (Target) then
         return True;
      end if;
      Retire ("local-delivery-state-v1");
      Retire ("local-delivery-journal-v1");
      Retire ("local-delivery-reservations-v1");
      Retire ("timeline-v1");
      if Removed then
         Log_Migration (Target, "earlier-store-removed", "maildir-ready", 0);
      else
         Log_Migration (Target, "earlier-store-kept", "not-removed", 0, True);
      end if;
      return Removed;
   end Retire_Legacy;

   procedure Migrate
     (Target   : Delivery_Target;
      Copies   : out Natural;
      Complete : out Boolean)
   is
      package Text_Maps is new Ada.Containers.Indefinite_Hashed_Maps
        (Key_Type => String, Element_Type => String,
         Hash => Ada.Strings.Hash, Equivalent_Keys => "=");
      package Present_Sets is new Ada.Containers.Indefinite_Hashed_Maps
        (Key_Type => String, Element_Type => Boolean,
         Hash => Ada.Strings.Hash, Equivalent_Keys => "=");

      Root        : constant String := Storage_Root (Target);
      Legacy_View : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Root, "timeline-v1"),
           Timeline_Name (Target.Timeline));
      Legacy_Entries : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (Root, "local-delivery-state-v1"),
              Timeline_Name (Target.Timeline)),
           "entries");

      --  The live page item of each entry, as text: the pages hold the
      --  counters merged into a post, which its state record does not.
      Page_Items : Text_Maps.Map;
      --  Arrival key and record file of each stored entry.
      type Record_Ref is record
         Arrival : Unbounded_String;
         Path    : Unbounded_String;
      end record;
      package Ref_Vectors is new Ada.Containers.Indefinite_Vectors
        (Index_Type => Positive, Element_Type => Record_Ref);
      Records  : Ref_Vectors.Vector;
      Existing : Present_Sets.Map;
      Cleared_Through : Unbounded_String;
      Failed   : Boolean := False;
      Counts   : array (Maildir.Copy_State) of Natural := [others => 0];
      Buckets  : array (Maildir.Copy_State) of Positive := [others => 1];

      function Read_JSON (Path : String; Ok : out Boolean) return Dasyure_JSON.Value is
         Text   : Unbounded_String;
         Status : Dasyure_FS.Bounded_Read_Status;
         use type Dasyure_FS.Bounded_Read_Status;
      begin
         Dasyure_FS.Read_Exact_File_Under (Root, Path, 4_194_304, Text, Status);
         Ok := Status = Dasyure_FS.Read_Succeeded;
         if not Ok then
            return Dasyure_JSON.Create_Null;
         end if;
         return Read (To_String (Text));
      exception
         when others =>
            Ok := False;
            return Dasyure_JSON.Create_Null;
      end Read_JSON;

      procedure Take_Page (Path : String) is
         Ok   : Boolean;
         Page : constant Dasyure_JSON.Value := Read_JSON (Path, Ok);
      begin
         if not Ok then
            Failed := True;
            return;
         end if;
         declare
            Items : constant Dasyure_JSON.Value :=
              Dasyure_JSON.Field (Page, "items");
         begin
            for Index in 1 .. Length (Items) loop
               declare
                  Item : constant Dasyure_JSON.Value := Get (Items, Index);
                  ID   : constant String := String_Field (Item, "entry_id");
               begin
                  if ID /= "" and then not Boolean_Field (Item, "deleted") then
                     Page_Items.Include (ID, Write (Item));
                  end if;
               end;
            end loop;
         end;
      end Take_Page;

      procedure Take_Page_Name (Name : String) is
      begin
         if Name'Length > 5
           and then Name (Name'Last - 4 .. Name'Last) = ".json"
         then
            Take_Page
              (Ada.Directories.Compose
                 (Ada.Directories.Compose (Legacy_View, "pages"), Name));
         end if;
      end Take_Page_Name;

      procedure Take_Record_Name (Name : String) is
         Path : constant String := Ada.Directories.Compose (Legacy_Entries, Name);
         Ok   : Boolean;
      begin
         if Name'Length <= 5 or else Name (Name'Last - 4 .. Name'Last) /= ".json"
         then
            return;
         end if;
         declare
            Value : constant Dasyure_JSON.Value := Read_JSON (Path, Ok);
            Key   : constant String :=
              (if Ok then String_Field (Dasyure_JSON.Field (Value, "mutation"),
                                        "entry_key")
               else "");
         begin
            if not Ok
              or else not Dasyure_Local_Delivery_Helpers.Valid_Order_Key (Key)
            then
               Failed := True;
               return;
            end if;
            Records.Append
              (Record_Ref'(To_Unbounded_String (Key), To_Unbounded_String (Path)));
         end;
      end Take_Record_Name;

      function Newer (Left, Right : Record_Ref) return Boolean is
        (Left.Arrival > Right.Arrival);
      package Sorting is new Ref_Vectors.Generic_Sorting ("<" => Newer);

      --  The item a stored record becomes, or Null when it has none.
      function Item_For (Mutation : Dasyure_JSON.Value)
        return Dasyure_JSON.Value
      is
         Item : Dasyure_JSON.Value := Create_Object;
         Deleted : constant Boolean :=
           String_Field (Mutation, "operation") = "delete";
         ID : constant String := String_Field (Mutation, "entry_id");
      begin
         if not Deleted and then Page_Items.Contains (ID) then
            return Read (Page_Items (ID));
         elsif not Deleted
           and then Dasyure_JSON.Has_Field (Mutation, "counter")
         then
            --  A counter alone, its post already out of the pages: there
            --  is nothing to show.
            return Dasyure_JSON.Create_Null;
         end if;
         Set_Field (Item, "entry_key", String_Field (Mutation, "entry_key"));
         Set_Field (Item, "mutation_key", String_Field (Mutation, "mutation_key"));
         Set_Field (Item, "entry_id", ID);
         Set_Field (Item, "object_id", String_Field (Mutation, "object_id"));
         Set_Field (Item, "revision",
                    (if Deleted then "" else String_Field (Mutation, "revision")));
         Set_Field (Item, "projection_kind",
                    String_Field (Mutation, "projection_kind"));
         Set_Field (Item, "deleted", Deleted);
         Set_Field (Item, "projection",
                    (if Deleted then Create_Object
                     else Dasyure_JSON.Field (Mutation, "projection")));
         Set_Field (Item, "source_revision",
                    (if Deleted then "" else String_Field (Mutation, "revision")));
         return Item;
      end Item_For;

      procedure Place_Item (Item : Dasyure_JSON.Value) is
         Name : constant Names.Copy_Name := Name_Of (Item);
         State : constant Maildir.Copy_State :=
           (if Boolean_Field (Item, "deleted") then Maildir.Gone_State
            elsif Target.Timeline = Notifications_Timeline
              and then Length (Cleared_Through) > 0
              and then String_Field (Item, "entry_key")
                <= To_String (Cleared_Through)
            then Maildir.Cur_State
            else Maildir.New_State);
         --  A tombstone a week old would be removed by the next purge:
         --  it is not copied.
         function Old_Tombstone return Boolean is
            Known : Boolean;
            Deleted : constant Ada.Calendar.Time :=
              Names.Reference_Time
                (Names.Make
                   (To_String (Name.Version), "0", To_String (Name.Entry_MD5),
                    To_String (Name.Object_MD5), To_String (Name.Kind),
                    To_String (Name.Version)),
                 Known);
         begin
            return State = Maildir.Gone_State and then Known
              and then Deleted < Ada.Calendar.Clock - Duration (Tombstone_Days * 86_400);
         end Old_Tombstone;
      begin
         if not Name.Valid then
            Failed := True;
            return;
         elsif Existing.Contains (Names.Image (Name)) or else Old_Tombstone then
            return;
         end if;
         if Counts (State) = Maildir.Bucket_Size then
            Buckets (State) := Buckets (State) + 1;
            Counts (State) := 0;
         end if;
         if Maildir.Place
           (Root, Maildir_Root (Target), State,
            Ada.Strings.Fixed.Tail
              (Ada.Strings.Fixed.Trim
                 (Positive'Image (Buckets (State)), Ada.Strings.Both), 4, '0'),
            Name, Write (Item))
         then
            Counts (State) := Counts (State) + 1;
            Copies := Copies + 1;
            if Copies mod 1_000 = 0 then
               Log_Migration (Target, "progress", "copies-written", Copies);
            end if;
         else
            Failed := True;
         end if;
      end Place_Item;
      --  The marker folder is empty; the timeline is ready once it is
      --  gone, as the disk says.
      function Marker_Removed return Boolean is
      begin
         Dasyure_FS.Delete_Directory (Migrating_Marker (Target));
         return Dasyure_FS.Probe_Path_Under (Root, Migrating_Marker (Target))
           = Dasyure_FS.Probe_Missing;
      exception
         when others =>
            return False;
      end Marker_Removed;
   begin
      Copies := 0;
      Complete := False;
      if not Is_Valid (Target) then
         return;
      elsif Ready (Target)
        and then Dasyure_FS.Probe_Path_Under (Root, Maildir_Root (Target))
          /= Dasyure_FS.Probe_Missing
      then
         Complete := Retire_Legacy (Target);
         return;
      elsif not Legacy_Present (Target) then
         --  No earlier store: nothing to migrate, and a marker left by a
         --  run that had already retired it marks nothing.
         Complete :=
           Dasyure_FS.Probe_Path_Under (Root, Migrating_Marker (Target))
             = Dasyure_FS.Probe_Missing
           or else Marker_Removed;
         return;
      elsif not Dasyure_FS.Durable_Create_Storage_Path_Under
        (Root, Migrating_Marker (Target))
      then
         Log_Migration (Target, "not-started", "marker-not-created", 0, True);
         return;
      end if;
      Log_Migration (Target, "started", "earlier-store-found", 0);

      --  What an earlier run wrote stays, and is not written twice; its
      --  buckets are filled on from where they are.
      declare
         List : constant Maildir.Listing := Read_Listing (Target);
      begin
         if not List.Complete then
            Log_Migration (Target, "not-started", "maildir-unreadable", 0, True);
            return;
         end if;
         for C of List.Copies loop
            Existing.Include (To_String (C.File), True);
         end loop;
         Buckets :=
           [Maildir.New_State  => Positive'Value (Maildir.Free_Bucket (List, Maildir.New_State)),
            Maildir.Cur_State  => Positive'Value (Maildir.Free_Bucket (List, Maildir.Cur_State)),
            Maildir.Gone_State => Positive'Value (Maildir.Free_Bucket (List, Maildir.Gone_State))];
      end;

      if Target.Timeline = Notifications_Timeline then
         declare
            Ok : Boolean;
            Mark : constant Dasyure_JSON.Value :=
              Read_JSON (Ada.Directories.Compose (Legacy_View, "watermark.json"), Ok);
         begin
            if Ok then
               Cleared_Through :=
                 To_Unbounded_String (String_Field (Mark, "cleared_through"));
            end if;
         end;
      end if;

      if Dasyure_FS.Probe_Path_Under
        (Root, Ada.Directories.Compose (Legacy_View, "head.json"))
        = Dasyure_FS.Probe_Present
      then
         Take_Page (Ada.Directories.Compose (Legacy_View, "head.json"));
         if Dasyure_FS.Probe_Path_Under
           (Root, Ada.Directories.Compose (Legacy_View, "pages"))
           = Dasyure_FS.Probe_Present
           and then not Dasyure_FS.Scan_Names_Under
             (Ada.Directories.Compose (Legacy_View, "pages"),
              Take_Page_Name'Access)
         then
            Failed := True;
         end if;
      end if;
      if Dasyure_FS.Probe_Path_Under (Root, Legacy_Entries)
        = Dasyure_FS.Probe_Present
        and then not Dasyure_FS.Scan_Names_Under
          (Legacy_Entries, Take_Record_Name'Access)
      then
         Failed := True;
      end if;
      if Failed then
         Log_Migration (Target, "stopped", "earlier-store-unreadable", 0, True);
         return;
      end if;

      --  Newest first: what the API reads while the rest is copied is the
      --  top of the timeline.
      Sorting.Sort (Records);
      for Ref of Records loop
         declare
            Ok : Boolean;
            Value : constant Dasyure_JSON.Value :=
              Read_JSON (To_String (Ref.Path), Ok);
         begin
            if not Ok then
               Failed := True;
            else
               declare
                  Mutation : constant Dasyure_JSON.Value :=
                    Dasyure_JSON.Field (Value, "mutation");
                  Item : constant Dasyure_JSON.Value := Item_For (Mutation);
               begin
                  if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                  then
                     Place_Item (Item);
                  else
                     Log_Migration (Target, "entry-left-out", "counter-only-record",
                                    Copies);
                  end if;
               end;
            end if;
         end;
      end loop;

      if Failed then
         Log_Migration (Target, "stopped", "copies-not-written", Copies, True);
      --  The Maildir exists even with nothing in it: an earlier store with
      --  no Maildir beside it is one not yet migrated.
      elsif not Dasyure_FS.Durable_Create_Storage_Path_Under
        (Root, Maildir_Root (Target))
      then
         Log_Migration (Target, "stopped", "maildir-not-created", Copies, True);
      elsif not Marker_Removed then
         Log_Migration (Target, "stopped", "marker-not-removed", Copies, True);
      else
         Log_Migration (Target, "finished", "timeline-ready", Copies);
         declare
            Index_Built : constant Boolean := Rebuild_Index (Target);
            pragma Unreferenced (Index_Built);
         begin
            Complete := Retire_Legacy (Target);
         end;
      end if;
   exception
      when Error : others =>
         Complete := False;
         Log_Migration
           (Target, "stopped", Ada.Exceptions.Exception_Name (Error), Copies, True);
   end Migrate;

   function First_Cursor (Target : Delivery_Target) return Timeline_Cursor is
   begin
      if not Is_Valid (Target) then
         return Null_Cursor;
      end if;
      return
        (Target_Timeline => Target.Timeline,
         Target_Owner    => Target.Owner,
         Before_Key      => Null_Unbounded_String,
         Page_Hint       => Null_Unbounded_String,
         Valid           => True);
   end First_Cursor;

   procedure Decode_Cursor
     (Target : Delivery_Target;
      Secret : String;
      Wire   : String;
      Cursor : out Timeline_Cursor;
      Status : out Cursor_Status)
   is
      Separator : Natural := 0;
   begin
      Cursor := Null_Cursor;
      if not Is_Valid (Target) then
         Status := Cursor_Invalid_Target;
         return;
      elsif Secret = "" then
         Status := Cursor_Invalid_Secret;
         return;
      elsif Wire'Length not in 66 .. Max_Cursor_Wire_Bytes then
         Status := Cursor_Invalid_Wire;
         return;
      end if;

      for Index in Wire'Range loop
         if Wire (Index) = '.' then
            if Separator /= 0 then
               Status := Cursor_Invalid_Wire;
               return;
            end if;
            Separator := Index;
         end if;
      end loop;
      if Separator = 0
        or else Separator = Wire'First
        or else Wire'Last - Separator /= 64
      then
         Status := Cursor_Invalid_Wire;
         return;
      end if;

      declare
         Encoded   : constant String := Wire (Wire'First .. Separator - 1);
         Signature : constant String := Wire (Separator + 1 .. Wire'Last);
         Expected  : constant String := Sign_Cursor (Secret, Encoded);
         --  A cursor a client got from an older release, still paging.
         Expected_Before : constant String :=
           Sign_Cursor
             (Secret, Encoded,
              Dasyure_Legacy_Fields.Legacy (Cursor_Domain));
         Decoded_OK : Boolean;
      begin
         if not Dasyure_Local_Delivery_Helpers.Constant_Time_Equal
           (Signature, Expected)
           and then not Dasyure_Local_Delivery_Helpers.Constant_Time_Equal
             (Signature, Expected_Before)
         then
            Status := Cursor_Invalid_Wire;
            return;
         end if;

         declare
            Payload : constant String := Base64URL_Decode (Encoded, Decoded_OK);
         begin
            if not Decoded_OK or else Payload'Length > 1_024 then
               Status := Cursor_Invalid_Wire;
               return;
            end if;
            declare
               Scan : constant Dasyure_JSON_Lexical_Boundary.Scan_Report :=
                 Dasyure_JSON_Lexical_Boundary.Scan_Object
                   (Payload, Dasyure_JSON_Lexical_Boundary.Timeline_Page);
            begin
               if Scan.Status =
                 Dasyure_JSON_Lexical_Boundary.Scan_Internal_Error
               then
                  Status := Cursor_Operational_Error;
                  return;
               elsif Scan.Status /= Dasyure_JSON_Lexical_Boundary.Scan_OK then
                  Status := Cursor_Invalid_Wire;
                  return;
               end if;
            end;

            declare
               Value : constant Dasyure_JSON.Value := Read (Payload);
               Owner : Unbounded_String;
               Before : Unbounded_String;
               Hint : Unbounded_String;
            begin
               if not Cursor_Field_Set_Valid (Value)
                 or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Value, "schema")) /=
                   Dasyure_JSON.Integer_Value
                 or else Natural_Field (Value, "schema") /= Schema
                 or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Value, "timeline")) /=
                   Dasyure_JSON.String_Value
                 or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Value, "owner")) /=
                   Dasyure_JSON.String_Value
                 or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Value, "before_key")) /=
                   Dasyure_JSON.String_Value
                 or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Value, "page_hint")) /=
                   Dasyure_JSON.String_Value
               then
                  Status := Cursor_Invalid_Wire;
                  return;
               end if;
               Owner := To_Unbounded_String (String_Field (Value, "owner"));
               Before :=
                 To_Unbounded_String (String_Field (Value, "before_key"));
               Hint :=
                 To_Unbounded_String (String_Field (Value, "page_hint"));
               if String_Field (Value, "timeline") /=
                    Timeline_Name (Target.Timeline)
                 or else Owner /= Target.Owner
                 or else not
                   Dasyure_Local_Delivery_Helpers.Valid_Cursor_Shape
                     (Target.Timeline,
                      To_String (Owner),
                      To_String (Before),
                      To_String (Hint))
               then
                  Status := Cursor_Invalid_Wire;
                  return;
               end if;
               Cursor :=
                 (Target_Timeline => Target.Timeline,
                  Target_Owner    => Owner,
                  Before_Key      => Before,
                  Page_Hint       => Hint,
                  Valid           => True);
               Status := Cursor_Ready;
            end;
         end;
      end;
   exception
      when Dasyure_JSON.Invalid_JSON =>
         Cursor := Null_Cursor;
         Status := Cursor_Invalid_Wire;
      when others =>
         Cursor := Null_Cursor;
         Status := Cursor_Operational_Error;
   end Decode_Cursor;

   procedure Encode_Cursor
     (Target : Delivery_Target;
      Secret : String;
      Cursor : Timeline_Cursor;
      Wire   : out Unbounded_String;
      Status : out Cursor_Status)
   is
   begin
      Wire := Null_Unbounded_String;
      if not Is_Valid (Target) then
         Status := Cursor_Invalid_Target;
         return;
      elsif Secret = "" then
         Status := Cursor_Invalid_Secret;
         return;
      elsif not Cursor.Valid
        or else Cursor.Target_Timeline /= Target.Timeline
        or else Cursor.Target_Owner /= Target.Owner
        or else not Dasyure_Local_Delivery_Helpers.Valid_Cursor_Shape
          (Cursor.Target_Timeline,
           To_String (Cursor.Target_Owner),
           To_String (Cursor.Before_Key),
           To_String (Cursor.Page_Hint))
      then
         Status := Cursor_Invalid_Wire;
         return;
      end if;

      declare
         Value : Dasyure_JSON.Value := Create_Object;
      begin
         Dasyure_JSON.Set_Field (Value, "schema", Schema);
         Dasyure_JSON.Set_Field (Value, "timeline", Timeline_Name (Cursor.Target_Timeline));
         Dasyure_JSON.Set_Field (Value, "owner", To_String (Cursor.Target_Owner));
         Dasyure_JSON.Set_Field (Value, "before_key", To_String (Cursor.Before_Key));
         Dasyure_JSON.Set_Field (Value, "page_hint", To_String (Cursor.Page_Hint));
         declare
            Payload : constant String := Write (Value);
            Encoded : constant String := Base64URL_Encode (Payload);
            Result  : constant String :=
              Encoded & "." & Sign_Cursor (Secret, Encoded);
         begin
            if Result'Length > Max_Cursor_Wire_Bytes then
               Status := Cursor_Operational_Error;
               return;
            end if;
            Wire := To_Unbounded_String (Result);
            Status := Cursor_Ready;
         end;
      end;
   exception
      when others =>
         Wire := Null_Unbounded_String;
         Status := Cursor_Operational_Error;
   end Encode_Cursor;

end Dasyure_Local_Delivery;
