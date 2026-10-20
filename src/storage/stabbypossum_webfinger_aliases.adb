with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_URL_Helpers;
with Stabbypossum_Webfinger_Alias_Helpers;

package body Stabbypossum_Webfinger_Aliases is
   use type Stabbypossum_JSON.Value_Kind;
   Schema : constant Positive := 1;

   protected State_Gate is
      entry Lock;
      procedure Unlock;
   private
      Busy : Boolean := False;
   end State_Gate;

   protected body State_Gate is
      entry Lock when not Busy is
      begin
         Busy := True;
      end Lock;

      procedure Unlock is
      begin
         Busy := False;
      end Unlock;
   end State_Gate;

   function State_Path (User_Root : String) return String is
     (Ada.Directories.Compose (User_Root, "webfinger-aliases.json"));

   function Empty_List return Stabbypossum_JSON.Value is
     (Create_Array);

   function Empty_State return Stabbypossum_JSON.Value is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Result, "schema", Schema);
      Stabbypossum_JSON.Set_Field (Result, "aliases", Empty_List);
      return Result;
   end Empty_State;

   procedure Load_State
     (User_Root : String;
      State     : out Stabbypossum_JSON.Value;
      Success   : out Boolean)
   is
      Path    : constant String := State_Path (User_Root);
      Raw     : Unbounded_String;
      Read_OK : Boolean := False;
   begin
      State := Empty_State;
      Success := False;
      if not Stabbypossum_FS.Exists_Under (User_Root, Path) then
         Success := True;
         return;
      end if;

      Stabbypossum_FS.Read_Exact_File_Under (User_Root, Path, Raw, Read_OK);
      if not Read_OK then
         return;
      end if;

      State := Read (To_String (Raw));
      Success := Stabbypossum_JSON.Kind (State) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (State, "schema")
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State, "schema"))
          = Stabbypossum_JSON.Integer_Value
        and then Integer'(Stabbypossum_JSON.Get (State, "schema")) = Schema
        and then Stabbypossum_JSON.Has_Field (State, "aliases")
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State, "aliases"))
          = Stabbypossum_JSON.Array_Value;

      if Success then
         declare
            Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (State, "aliases");
         begin
            if Length (Items) > Stabbypossum_Webfinger_Alias_Helpers.Max_Aliases
            then
               Success := False;
            else
               for Index in 1 .. Length (Items) loop
                  declare
                     Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
                  begin
                     if Stabbypossum_JSON.Kind (Item) /= Stabbypossum_JSON.String_Value then
                        Success := False;
                        exit;
                     end if;
                     declare
                        Value : constant String := String'(Stabbypossum_JSON.Get (Item));
                     begin
                        if not Stabbypossum_Webfinger_Alias_Helpers.Valid (Value)
                          or else
                            Stabbypossum_Webfinger_Alias_Helpers.Normalize (Value)
                              /= Value
                        then
                           Success := False;
                           exit;
                        end if;
                     end;
                  end;
               end loop;
            end if;
         end;
      end if;
   exception
      when others =>
         State := Empty_State;
         Success := False;
   end Load_State;

   function Save_State
     (User_Root : String;
      State     : Stabbypossum_JSON.Value) return Boolean
   is
      Path : constant String := State_Path (User_Root);
   begin
      return Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
        (User_Root, Path, Write (State), True);
   exception
      when others =>
         return False;
   end Save_State;

   function Contains (Items : Stabbypossum_JSON.Value; Alias : String) return Boolean is
   begin
      for Index in 1 .. Length (Items) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
         begin
            if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
              and then String'(Stabbypossum_JSON.Get (Item)) = Alias
            then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Contains;

   function List_JSON
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value
   is
      State   : Stabbypossum_JSON.Value;
      Load_OK : Boolean := False;
   begin
      Load_State (To_String (User.Basedir), State, Load_OK);
      if Load_OK then
         return Stabbypossum_JSON.Field (State, "aliases");
      end if;
      return Empty_List;
   end List_JSON;

   procedure Add
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Alias   : String;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text)
   is
      Raw : constant String := Ada.Strings.Fixed.Trim (Alias, Ada.Strings.Both);
      Locked : Boolean := False;
      Conflict : Boolean := False;
      Scan_Valid : Boolean := True;
      Existing_Owner : Unbounded_String;
   begin
      Success := False;
      Error := Null_Unbounded_String;
      if not Stabbypossum_Webfinger_Alias_Helpers.Valid (Raw) then
         Error := To_Unbounded_String ("invalid-webfinger-alias");
         Stabbypossum_Log.Debug_XULF
           (Context => "webfinger.alias",
            Event   => "rejected",
            Reason  => "invalid-webfinger-alias",
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-f25360fb-55bd-4689-a64d-a6ed8da68102",
            Extra   =>
              Stabbypossum_Log.Field ("action", "add-webfinger-alias")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("alias", "invalid")
              & Stabbypossum_Log.Field ("input-bytes", Raw'Length)
              & Stabbypossum_Log.Field ("success", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,alias,input-bytes,success,retry");
         return;
      end if;

      declare
         Normal : constant String :=
           Stabbypossum_Webfinger_Alias_Helpers.Normalize (Raw);
         Alias_UID : constant String :=
           Stabbypossum_Webfinger_Alias_Helpers.UID (Normal);
         Alias_Host : constant String :=
           Stabbypossum_Webfinger_Alias_Helpers.Host (Normal);

         procedure Inspect_User (Path : String) is
            State : Stabbypossum_JSON.Value;
            OK    : Boolean := False;
         begin
            Load_State (Path, State, OK);
            if not OK then
               Scan_Valid := False;
               return;
            end if;
            declare
               Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (State, "aliases");
            begin
               if Contains (Items, Normal) then
                  Conflict := True;
                  Existing_Owner := To_Unbounded_String
                    (Ada.Directories.Simple_Name (Path));
               end if;
            end;
         end Inspect_User;

         Users_Root : constant String := Ada.Directories.Compose
           (To_String (Config.Basedir), "user");
      begin
         if Alias_UID = To_String (User.UID)
           and then Stabbypossum_URL_Helpers.Normalize_Host (Alias_Host)
             = Stabbypossum_URL_Helpers.Normalize_Host (To_String (Config.Host))
         then
            Error := To_Unbounded_String ("alias-is-canonical-account");
            Stabbypossum_Log.Debug_XULF
              (Context => "webfinger.alias",
               Event   => "rejected",
               Reason  => "alias-is-canonical-account",
               File    => "src/storage/stabbypossum_webfinger_aliases.adb",
               Line    => 1,
               Site    => "xulf-9a12409b-f1b6-43fc-9e14-96e77d8a6167",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "add-webfinger-alias")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("alias", Normal)
                 & Stabbypossum_Log.Field ("alias-uid", Alias_UID)
                 & Stabbypossum_Log.Field ("alias-host", Alias_Host)
                 & Stabbypossum_Log.Field ("success", "false")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uid,alias,alias-uid,alias-host,success,retry");
            return;
         end if;

         State_Gate.Lock;
         Locked := True;
         Scan_Valid := Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
           (Users_Root, Inspect_User'Access) and then Scan_Valid;
         if not Scan_Valid then
            Error := To_Unbounded_String ("cannot-verify-alias-uniqueness");
         elsif Conflict then
            Error := To_Unbounded_String
              ((if To_String (Existing_Owner) = To_String (User.UID)
                then "alias-already-added" else "alias-already-in-use"));
         else
            declare
               State : Stabbypossum_JSON.Value;
               Load_OK : Boolean := False;
            begin
               Load_State (To_String (User.Basedir), State, Load_OK);
               if not Load_OK then
                  Error := To_Unbounded_String ("webfinger-alias-state-invalid");
               else
                  declare
                     Items : Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (State, "aliases");
                  begin
                     if not Stabbypossum_Webfinger_Alias_Helpers.Can_Add
                       (Length (Items))
                     then
                        Error := To_Unbounded_String ("webfinger-alias-limit-reached");
                     else
                        Append (Items, Create (Normal));
                        Stabbypossum_JSON.Set_Field (State, "aliases", Items);
                        Success := Save_State (To_String (User.Basedir), State);
                        if not Success then
                           Error := To_Unbounded_String ("cannot-save-webfinger-alias");
                        end if;
                     end if;
                  end;
               end if;
            end;
         end if;
         State_Gate.Unlock;
         Locked := False;

         Stabbypossum_Log.Debug_XULF
           (Context => "webfinger.alias",
            Event   => (if Success then "created" else "rejected"),
            Reason  => (if Success then "alias-persisted" else To_String (Error)),
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-60bfecf0-f4ad-47c6-9d5f-5af6ab812652",
            Extra   =>
              Stabbypossum_Log.Field ("action", "add-webfinger-alias")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("alias", Normal)
              & Stabbypossum_Log.Field ("alias-uid", Alias_UID)
              & Stabbypossum_Log.Field ("alias-host", Alias_Host)
              & Stabbypossum_Log.Field ("success", Boolean'Image (Success))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,alias,alias-uid,alias-host,success,retry");
      end;
   exception
      when Failure : others =>
         if Locked then
            State_Gate.Unlock;
         end if;
         Success := False;
         Error := To_Unbounded_String ("webfinger-alias-add-failed");
         Stabbypossum_Log.Error_XULF
           (Context => "webfinger.alias",
            Event   => "failed",
            Reason  => "alias-add-exception",
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-f8822711-7e3a-41e8-8b76-e7ca8c75fd97",
            Extra   =>
              Stabbypossum_Log.Field ("action", "add-webfinger-alias")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("success", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,exception,success,retry");
   end Add;

   procedure Remove
     (User    : Stabbypossum_Storage.User;
      Alias   : String;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text)
   is
      Raw : constant String := Ada.Strings.Fixed.Trim (Alias, Ada.Strings.Both);
      Locked : Boolean := False;
   begin
      Success := False;
      Error := Null_Unbounded_String;
      if not Stabbypossum_Webfinger_Alias_Helpers.Valid (Raw) then
         Error := To_Unbounded_String ("invalid-webfinger-alias");
         Stabbypossum_Log.Debug_XULF
           (Context => "webfinger.alias",
            Event   => "rejected",
            Reason  => "invalid-webfinger-alias",
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-61437bc3-37f3-4455-98f6-5cf064b201c2",
            Extra   =>
              Stabbypossum_Log.Field ("action", "remove-webfinger-alias")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("alias", "invalid")
              & Stabbypossum_Log.Field ("input-bytes", Raw'Length)
              & Stabbypossum_Log.Field ("success", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,alias,input-bytes,success,retry");
         return;
      end if;

      declare
         Normal : constant String :=
           Stabbypossum_Webfinger_Alias_Helpers.Normalize (Raw);
         State : Stabbypossum_JSON.Value;
         Load_OK : Boolean := False;
      begin
         State_Gate.Lock;
         Locked := True;
         Load_State (To_String (User.Basedir), State, Load_OK);
         if not Load_OK then
            Error := To_Unbounded_String ("webfinger-alias-state-invalid");
         else
            declare
               Existing : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (State, "aliases");
               Updated  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
               Removed  : Boolean := False;
            begin
               for Index in 1 .. Length (Existing) loop
                  declare
                     Item : constant Stabbypossum_JSON.Value := Get (Existing, Index);
                  begin
                     if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                       and then String'(Stabbypossum_JSON.Get (Item)) = Normal
                     then
                        Removed := True;
                     else
                        Append (Updated, Item);
                     end if;
                  end;
               end loop;
               if not Removed then
                  Error := To_Unbounded_String ("webfinger-alias-not-found");
               else
                  Stabbypossum_JSON.Set_Field (State, "aliases", Updated);
                  Success := Save_State (To_String (User.Basedir), State);
                  if not Success then
                     Error := To_Unbounded_String ("cannot-save-webfinger-alias");
                  end if;
               end if;
            end;
         end if;
         State_Gate.Unlock;
         Locked := False;

         Stabbypossum_Log.Debug_XULF
           (Context => "webfinger.alias",
            Event   => (if Success then "removed" else "rejected"),
            Reason  => (if Success then "alias-removed" else To_String (Error)),
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-451349a8-c161-4b85-b91a-e32b6987c5e2",
            Extra   =>
              Stabbypossum_Log.Field ("action", "remove-webfinger-alias")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("alias", Normal)
              & Stabbypossum_Log.Field ("success", Boolean'Image (Success))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,alias,success,retry");
      end;
   exception
      when Failure : others =>
         if Locked then
            State_Gate.Unlock;
         end if;
         Success := False;
         Error := To_Unbounded_String ("webfinger-alias-remove-failed");
         Stabbypossum_Log.Error_XULF
           (Context => "webfinger.alias",
            Event   => "failed",
            Reason  => "alias-remove-exception",
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-fc594340-678b-4327-a585-bdde64e08b79",
            Extra   =>
              Stabbypossum_Log.Field ("action", "remove-webfinger-alias")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("success", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,exception,success,retry");
   end Remove;

   function Resolve
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Account : String;
      Result  : out Stabbypossum_Storage.User) return Boolean
   is
      Found_UID : Unbounded_String;
      Duplicate : Boolean := False;
      Scan_Valid : Boolean := True;
   begin
      if not Stabbypossum_Webfinger_Alias_Helpers.Valid (Account) then
         Stabbypossum_Log.Debug_XULF
           (Context => "webfinger.alias",
            Event   => "not-found",
            Reason  => "invalid-webfinger-alias",
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-d3eb6378-8185-40e2-8e4e-ceb81c0442e2",
            Extra   =>
              Stabbypossum_Log.Field ("action", "resolve-webfinger-alias")
              & Stabbypossum_Log.Field ("alias", "invalid")
              & Stabbypossum_Log.Field ("input-bytes", Account'Length)
              & Stabbypossum_Log.Field ("resolved", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,alias,input-bytes,resolved,retry");
         return False;
      end if;

      declare
         Normal : constant String :=
           Stabbypossum_Webfinger_Alias_Helpers.Normalize (Account);

         procedure Inspect_User (Path : String) is
            State : Stabbypossum_JSON.Value;
            OK    : Boolean := False;
         begin
            Load_State (Path, State, OK);
            if not OK then
               Scan_Valid := False;
               return;
            end if;
            declare
               Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (State, "aliases");
            begin
               if Contains (Items, Normal) then
                  if Length (Found_UID) > 0 then
                     Duplicate := True;
                  else
                     Found_UID := To_Unbounded_String
                       (Ada.Directories.Simple_Name (Path));
                  end if;
               end if;
            end;
         end Inspect_User;

         Users_Root : constant String := Ada.Directories.Compose
           (To_String (Config.Basedir), "user");
         Scan_OK : constant Boolean :=
           Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
             (Users_Root, Inspect_User'Access);
         Resolved : constant Boolean := Scan_OK
           and then Scan_Valid
           and then not Duplicate
           and then Length (Found_UID) > 0
           and then Stabbypossum_Storage.Open_User
             (Config, To_String (Found_UID), Result);
      begin
         Stabbypossum_Log.Debug_XULF
           (Context => "webfinger.alias",
            Event   => (if Resolved then "resolved" else "not-found"),
            Reason  =>
              (if not Scan_OK then "user-scan-failed"
               elsif not Scan_Valid then "alias-state-invalid"
               elsif Duplicate then "duplicate-alias-state"
               elsif Length (Found_UID) = 0 then "alias-not-registered"
               elsif not Resolved then "alias-owner-unavailable"
               else "canonical-actor-resolved"),
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-7b12c6c8-8937-43cc-95c4-51c5e21f4548",
            Extra   =>
              Stabbypossum_Log.Field ("action", "resolve-webfinger-alias")
              & Stabbypossum_Log.Field ("alias", Normal)
              & Stabbypossum_Log.Field
                ("canonical-uid",
                 (if Length (Found_UID) > 0 then To_String (Found_UID)
                  else "n/a"))
              & Stabbypossum_Log.Field ("scan-complete", Boolean'Image (Scan_OK))
              & Stabbypossum_Log.Field ("state-valid", Boolean'Image (Scan_Valid))
              & Stabbypossum_Log.Field ("duplicate", Boolean'Image (Duplicate))
              & Stabbypossum_Log.Field ("resolved", Boolean'Image (Resolved))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,alias,canonical-uid,scan-complete,state-valid,duplicate,"
              & "resolved,retry");
         return Resolved;
      end;
   exception
      when Failure : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "webfinger.alias",
            Event   => "failed",
            Reason  => "alias-resolution-exception",
            File    => "src/storage/stabbypossum_webfinger_aliases.adb",
            Line    => 1,
            Site    => "xulf-e82630fc-fe43-45c5-ad2d-ddbb26823c6c",
            Extra   =>
              Stabbypossum_Log.Field ("action", "resolve-webfinger-alias")
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("resolved", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,exception,resolved,retry");
         return False;
   end Resolve;

   function Host_Is_Configured_Alias
     (Config : Stabbypossum_Server_Config.Server_Config;
      Host   : String) return Boolean
   is
      Wanted : constant String := Stabbypossum_URL_Helpers.Normalize_Host (Host);
      Found  : Boolean := False;

      procedure Inspect_User (Path : String) is
         State : Stabbypossum_JSON.Value;
         OK    : Boolean := False;
      begin
         Load_State (Path, State, OK);
         if not OK then
            return;
         end if;
         declare
            Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (State, "aliases");
         begin
            for Index in 1 .. Length (Items) loop
               declare
                  Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
               begin
                  if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                     declare
                        Value : constant String := String'(Stabbypossum_JSON.Get (Item));
                     begin
                        if Stabbypossum_Webfinger_Alias_Helpers.Valid (Value)
                          and then Stabbypossum_URL_Helpers.Normalize_Host
                            (Stabbypossum_Webfinger_Alias_Helpers.Host (Value))
                            = Wanted
                        then
                           Found := True;
                           return;
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
      end Inspect_User;

      Users_Root : constant String := Ada.Directories.Compose
        (To_String (Config.Basedir), "user");
      Scan_OK : Boolean;
   begin
      if Wanted = "" then
         return False;
      end if;
      Scan_OK := Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
        (Users_Root, Inspect_User'Access);
      return Scan_OK and then Found;
   exception
      when others =>
         return False;
   end Host_Is_Configured_Alias;

   function Recipient_Is_User_Alias
     (User      : Stabbypossum_Storage.User;
      Recipient : String) return Boolean
   is
      Items : constant Stabbypossum_JSON.Value := List_JSON (User);
   begin
      if Recipient'Length = 0
        or else Recipient'Length > Stabbypossum_URL_Helpers.Max_URL_Length
        or else not Stabbypossum_URL_Helpers.Resource_Is_URL_Form (Recipient)
        or else not Stabbypossum_URL_Helpers.Resource_URL_Valid (Recipient)
        or else Stabbypossum_JSON.Kind (Items) /= Stabbypossum_JSON.Array_Value
      then
         return False;
      end if;

      declare
         Recipient_UID : constant String :=
           Stabbypossum_URL_Helpers.Resource_URL_UID (Recipient);
         Recipient_Host : constant String := Stabbypossum_URL_Helpers.Normalize_Host
           (Stabbypossum_URL_Helpers.Resource_URL_Host (Recipient));
         Aliases : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Items);
      begin
         for Index in 1 .. Length (Aliases) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Get (Aliases, Index);
            begin
               if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                  declare
                     Value : constant String := String'(Stabbypossum_JSON.Get (Item));
                  begin
                     if Stabbypossum_Webfinger_Alias_Helpers.Valid (Value)
                       and then Stabbypossum_Webfinger_Alias_Helpers.UID (Value)
                         = Recipient_UID
                       and then Stabbypossum_URL_Helpers.Normalize_Host
                         (Stabbypossum_Webfinger_Alias_Helpers.Host (Value))
                         = Recipient_Host
                     then
                        return True;
                     end if;
                  end;
               end if;
            end;
         end loop;
      end;
      return False;
   exception
      when others =>
         return False;
   end Recipient_Is_User_Alias;

   function Activity_Targets_User_Alias
     (User     : Stabbypossum_Storage.User;
      Activity : Stabbypossum_JSON.Value) return Boolean
   is
      function Contains_Alias
        (Value : Stabbypossum_JSON.Value) return Boolean
      is
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
            return Recipient_Is_User_Alias (User, String'(Stabbypossum_JSON.Get (Value)));
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Array_Value then
            declare
               Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Value);
            begin
               for Index in 1 .. Length (Items) loop
                  if Contains_Alias (Get (Items, Index)) then
                     return True;
                  end if;
               end loop;
            end;
         end if;
         return False;
      end Contains_Alias;

      function Envelope_Targets_Alias
        (Value : Stabbypossum_JSON.Value) return Boolean
      is
      begin
         return Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value
           and then
             (Contains_Alias
                ((if Stabbypossum_JSON.Has_Field (Value, "to")
                  then Stabbypossum_JSON.Field (Value, "to") else Stabbypossum_JSON.Create_Null))
              or else Contains_Alias
                ((if Stabbypossum_JSON.Has_Field (Value, "cc")
                  then Stabbypossum_JSON.Field (Value, "cc") else Stabbypossum_JSON.Create_Null)));
      end Envelope_Targets_Alias;

      Object : constant Stabbypossum_JSON.Value :=
        (if Stabbypossum_JSON.Kind (Activity) = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Has_Field (Activity, "object")
         then Stabbypossum_JSON.Field (Activity, "object")
         else Stabbypossum_JSON.Create_Null);
   begin
      return Envelope_Targets_Alias (Activity)
        or else Envelope_Targets_Alias (Object)
        or else
          (Stabbypossum_JSON.Kind (Activity) = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Has_Field (Activity, "type")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Activity, "type")) =
             Stabbypossum_JSON.String_Value
           and then String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (Activity, "type"))) = "Block"
           and then Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.String_Value
           and then Recipient_Is_User_Alias (User, String'(Stabbypossum_JSON.Get (Object))));
   exception
      when others =>
         return False;
   end Activity_Targets_User_Alias;

   function Activity_Targets_Configured_Alias
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Activity : Stabbypossum_JSON.Value) return Boolean
   is
      Users_Root : constant String := Ada.Directories.Compose
        (To_String (Config.Basedir), "user");
      Found : Boolean := False;

      procedure Inspect_User (Path : String) is
         UID : constant String := Ada.Directories.Simple_Name (Path);
         Local_User : Stabbypossum_Storage.User;
      begin
         if not Found
           and then UID /= "."
           and then UID /= ".."
           and then Stabbypossum_Storage.Open_User (Config, UID, Local_User)
           and then Activity_Targets_User_Alias (Local_User, Activity)
         then
            Found := True;
         end if;
      end Inspect_User;

      Scan_OK : Boolean;
   begin
      Scan_OK := Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
        (Users_Root, Inspect_User'Access);
      return Scan_OK and then Found;
   exception
      when others =>
         return False;
   end Activity_Targets_Configured_Alias;
end Stabbypossum_Webfinger_Aliases;
