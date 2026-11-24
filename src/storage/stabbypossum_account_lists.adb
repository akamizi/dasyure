with Ada.Calendar;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Stabbypossum_Account_Import_Helpers;
with Native_JSON_Values;
with Stabbypossum_FS;
with Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Queue_Common;
with Stabbypossum_Queue;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_Account_Lists is

   use Ada.Strings.Unbounded;
   use type Ada.Directories.File_Size;
   use type Native_JSON_Values.Value_Kind;

   package String_Sets is new Ada.Containers.Indefinite_Ordered_Sets
     (Element_Type => String);

   package String_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   function Import_Root (User : Stabbypossum_Storage.User) return String is
     (Ada.Directories.Compose (To_String (User.Basedir), "account-import"));

   --  The file naming the latest batch of a list.
   function Latest_Path
     (User : Stabbypossum_Storage.User;
      Kind : List_Kind) return String is
     (Ada.Directories.Compose (Import_Root (User), "latest-" & Name (Kind)));

   Meta_Name : constant String := "batch.json";

   procedure Resolve
     (Name  : String;
      Found : out Boolean;
      Kind  : out List_Kind) is
   begin
      Found := False;
      Kind := Followers;
      for K in List_Kind loop
         if Name = Stabbypossum_Account_Lists.Name (K) then
            Found := True;
            Kind := K;
            return;
         end if;
      end loop;
   end Resolve;

   function Name (Kind : List_Kind) return String is
     (case Kind is
        when Followers => "followers",
        when Following => "following",
        when Muted     => "muted",
        when Blocked   => "blocked",
        when Policy    => "policy");

   function Account_Address
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String) return String
   is
      Object : Stabbypossum_JSON.Value;
      URL    : constant String (1 .. Actor'Length) := Actor;
   begin
      if URL'Length in 1 .. Stabbypossum_URL_Helpers.Max_URL_Length
        and then Stabbypossum_Storage.Get_Object (Config, Actor, Object)
      then
         declare
            Handle : constant String :=
              Stabbypossum_JSON.String_Field (Object, "preferredUsername")
              & "@" & Stabbypossum_URL_Helpers.Host_Part (URL);
         begin
            if Handle'Last < Positive'Last
              and then Stabbypossum_Account_Import_Helpers.Valid_Handle (Handle)
            then
               return Handle;
            end if;
         end;
      end if;
      if Stabbypossum_Account_Import_Helpers.Valid_Actor_URL (Actor) then
         return Actor;
      end if;
      return "";
   end Account_Address;

   function Export
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Kind   : List_Kind) return String
   is
      Lines : String_Sets.Set;
      Text  : Unbounded_String;

      procedure Add (Actors : Stabbypossum_JSON.Value) is
      begin
         for Index in 1 .. Stabbypossum_JSON.Length (Actors) loop
            declare
               Item : constant Stabbypossum_JSON.Value :=
                 Stabbypossum_JSON.Get (Actors, Index);
            begin
               if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                  declare
                     Actor   : constant String := String'(Stabbypossum_JSON.Get (Item));
                     Address : constant String :=
                       Account_Address (Config, Actor);
                  begin
                     if Address /= "" then
                        Lines.Include
                          (case Kind is
                             when Following =>
                               Address & ","
                               & (if Stabbypossum_Storage.Is_Limited (User, Actor)
                                  then "false" else "true")
                               & ",false,",
                             when Muted => Address & ",true",
                             when Followers | Blocked | Policy => Address);
                     end if;
                  end;
               end if;
            end;
         end loop;
      end Add;
   begin
      case Kind is
         when Followers =>
            Add (Stabbypossum_Storage.Contact_List (User, "followers"));
         when Following =>
            Add (Stabbypossum_Storage.Contact_List (User, "following"));
            Append (Text, Stabbypossum_Account_Import_Helpers.Header_Field
                    & ",Show boosts,Notify on new posts,Languages"
                    & ASCII.LF);
         when Muted =>
            Add (Stabbypossum_Storage.Muted_List (User));
            Append (Text, Stabbypossum_Account_Import_Helpers.Header_Field
                    & ",Hide notifications" & ASCII.LF);
         when Blocked =>
            Add (Stabbypossum_Storage.Blocked_List (User));
         when Policy =>
            Append (Text, "Account,Reason,Latency,Maximum,Period,Resurrected,Flag"
                    & ASCII.LF);
            declare
               Home : constant String := To_String (User.Basedir);

               procedure Row_Line
                 (Item : Stabbypossum_Remote_Policy_Rows.Row)
               is
                  Rule : constant Stabbypossum_Remote_Policy.Limit :=
                    Stabbypossum_Remote_Policy_Rows.Effective
                      (Item, Instance => False);
                  Address : constant String :=
                    Account_Address (Config, To_String (Item.Target));

                  function Image (N : Natural) return String is
                    (Ada.Strings.Fixed.Trim
                       (Natural'Image (N), Ada.Strings.Both));
               begin
                  Lines.Include
                    ((if Address /= "" then Address
                      else To_String (Item.Target))
                     & "," & Stabbypossum_Remote_Policy_Rows.Flag_Name
                               (To_String (Config.Basedir),
                                To_String (Item.Reason))
                     & "," & Image (Rule.Latency)
                     & "," & Image (Rule.Maximum)
                     & "," & Stabbypossum_Remote_Policy_Rows.Period_Name
                               (Rule.Per)
                     & "," & (if Item.Resurrected then "true" else "false")
                     & "," & To_String (Item.Reason));
               end Row_Line;
            begin
               if not Stabbypossum_Remote_Policy_Rows.Scan
                 (Home, Ada.Directories.Compose (Home, "policy"),
                  Row_Line'Access)
               then
                  Stabbypossum_Log.Error_XULF
                    (Context => "account.lists",
                     Event   => "export-partial",
                     Reason  => "policy-table-unreadable",
                     File    => "src/storage/stabbypossum_account_lists.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "uid,retry");
               end if;
            end;
      end case;
      for Line of Lines loop
         Append (Text, Line & ASCII.LF);
      end loop;
      return To_String (Text);
   end Export;

   function Batch_Directory
     (User  : Stabbypossum_Storage.User;
      Batch : String) return String is
     (Ada.Directories.Compose (Import_Root (User), Batch));

   function Start_Import
     (User : Stabbypossum_Storage.User;
      Kind : List_Kind;
      Path : String) return Start_Status
   is
      Operations : String_Vectors.Vector;
      Accounts   : String_Vectors.Vector;
      Invalid    : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Invalid_Count : Natural := 0;
      Not_Queued : Natural := 0;
      BOM : constant String :=
        Character'Val (16#EF#) & Character'Val (16#BB#)
        & Character'Val (16#BF#);

      function New_Batch return String is
         Stamp : constant String :=
           Ada.Strings.Fixed.Trim
             (Long_Long_Integer'Image (Stabbypossum_Queue_Common.Queue_Seconds_Now),
              Ada.Strings.Both);
         Salt  : constant String :=
           GNAT.MD5.Digest
             (Duration'Image (Ada.Calendar.Seconds (Ada.Calendar.Clock))
              & Name (Kind) & To_String (User.UID));
      begin
         return Stamp & "-" & Salt (Salt'First .. Salt'First + 7);
      end New_Batch;

      procedure Take (Line : String; Number : Positive) is
         use Stabbypossum_Account_Import_Helpers;
         Kind_Of_Line : constant Line_Kind :=
           (if Line'Last < Positive'Last then Classify (Line)
            else Invalid_Line);
      begin
         case Kind_Of_Line is
            when Blank_Line | Header_Line =>
               null;
            when Account_Line =>
               Accounts.Append (Field (Line, 1));
               Operations.Append
                 (case Kind is
                    when Following =>
                      (if Field (Line, 2) = "false"
                       then "follow_limited" else "follow"),
                    when Muted => "mute",
                    when Blocked | Followers | Policy => "block");
            when Invalid_Line =>
               Invalid_Count := Invalid_Count + 1;
               if Invalid_Count <= Max_Listed then
                  declare
                     Entry_Value : Stabbypossum_JSON.Value :=
                       Stabbypossum_JSON.Create_Object;
                  begin
                     Stabbypossum_JSON.Set_Field (Entry_Value, "line", Number);
                     Stabbypossum_JSON.Set_Field
                       (Entry_Value, "text",
                        (if Line'Length > 200
                         then Line (Line'First .. Line'First + 199)
                         else Line));
                     Stabbypossum_JSON.Append (Invalid, Entry_Value);
                  end;
               end if;
         end case;
      end Take;
   begin
      if not Importable (Kind) then
         return Not_Importable;
      elsif Path = "" or else not Stabbypossum_FS.Exists (Path)
        or else Stabbypossum_FS.Size (Path) = 0
      then
         return Not_A_File;
      elsif Stabbypossum_FS.Size (Path) > Max_Upload_Bytes then
         return Too_Large;
      end if;

      declare
         Raw  : constant String :=
           Stabbypossum_FS.Read_Text_File_Under
             (Ada.Directories.Containing_Directory (Path), Path);
         Text : constant String :=
           (if Raw'Length >= 3 and then Raw (Raw'First .. Raw'First + 2) = BOM
            then Raw (Raw'First + 3 .. Raw'Last) else Raw);
         First  : Natural := Text'First;
         Number : Positive := 1;
      begin
         while First <= Text'Last loop
            declare
               Stop : constant Natural :=
                 Ada.Strings.Fixed.Index (Text (First .. Text'Last), (1 => ASCII.LF));
               Last : constant Natural :=
                 (if Stop = 0 then Text'Last else Stop - 1);
            begin
               Take (Text (First .. Last), Number);
               exit when Stop = 0 or else Natural (Accounts.Length) > Max_Accounts;
               First := Stop + 1;
               Number := Number + 1;
            end;
         end loop;
      end;

      if Natural (Accounts.Length) > Max_Accounts then
         return Too_Many;
      elsif Accounts.Is_Empty and then Invalid_Count = 0 then
         return Not_A_File;
      end if;

      declare
         Batch : constant String := New_Batch;
         Dir   : constant String := Batch_Directory (User, Batch);
         Meta  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;

         function Write_Meta return Boolean is
         begin
            Stabbypossum_JSON.Set_Field (Meta, "list", Name (Kind));
            Stabbypossum_JSON.Set_Field
              (Meta, "created", Stabbypossum_Queue_Common.ISO_UTC_Now);
            Stabbypossum_JSON.Set_Field
              (Meta, "accounts", Natural (Accounts.Length));
            Stabbypossum_JSON.Set_Field (Meta, "not_queued", Not_Queued);
            Stabbypossum_JSON.Set_Field (Meta, "invalid_count", Invalid_Count);
            Stabbypossum_JSON.Set_Field (Meta, "invalid", Invalid);
            return Stabbypossum_FS.Write_Text_File_Under
              (Dir, Ada.Directories.Compose (Dir, Meta_Name),
               Stabbypossum_JSON.Write (Meta));
         end Write_Meta;
      begin
         Stabbypossum_FS.Create_Path (Dir);
         if not Write_Meta
           or else not Stabbypossum_FS.Write_Text_File_Under
             (Import_Root (User), Latest_Path (User, Kind), Batch)
         then
            Stabbypossum_Log.Error_XULF
              (Context => "account-import.upload",
               Event   => "batch-write-failed",
               Reason  => "batch-not-written",
               File    => "src/storage/stabbypossum_account_lists.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("list", Name (Kind))
                 & Stabbypossum_Log.Field ("batch", Batch)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,list,batch,retry");
            return Queue_Failed;
         end if;

         for Index in Accounts.First_Index .. Accounts.Last_Index loop
            if not Stabbypossum_Storage.Enqueue_Account_Import
              (User, Operations (Index), Accounts (Index), Batch)
            then
               Not_Queued := Not_Queued + 1;
            end if;
         end loop;

         Stabbypossum_Log.Info_XULF
           (Context => "account-import.upload",
            Event   => "batch-queued",
            Reason  => "account-list-uploaded",
            File    => "src/storage/stabbypossum_account_lists.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("list", Name (Kind))
              & Stabbypossum_Log.Field ("batch", Batch)
              & Stabbypossum_Log.Field ("accounts", Natural (Accounts.Length))
              & Stabbypossum_Log.Field ("invalid", Invalid_Count)
              & Stabbypossum_Log.Field ("not-queued", Not_Queued)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "uid,list,batch,accounts,invalid,not-queued,retry");

         if Not_Queued > 0 then
            Stabbypossum_Log.Error_XULF
              (Context => "account-import.upload",
               Event   => "lines-not-queued",
               Reason  => "spool-publish-failed",
               File    => "src/storage/stabbypossum_account_lists.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("list", Name (Kind))
                 & Stabbypossum_Log.Field ("batch", Batch)
                 & Stabbypossum_Log.Field ("not-queued", Not_Queued)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,list,batch,not-queued,retry");
            if not Write_Meta then
               null;  --  the page will count them as still running
            end if;
            return Queue_Failed;
         end if;
      end;
      return Started;
   end Start_Import;

   function Summary
     (User : Stabbypossum_Storage.User;
      Kind : List_Kind) return Import_Summary
   is
      Result : Import_Summary;
      Latest : constant String := Latest_Path (User, Kind);
   begin
      Result.Failures := Stabbypossum_JSON.Create_Array;
      Result.Invalid := Stabbypossum_JSON.Create_Array;
      if not Stabbypossum_FS.Exists (Latest) then
         return Result;
      end if;

      declare
         Batch : constant String :=
           Stabbypossum_Account_Import_Helpers.Trimmed
             (Stabbypossum_FS.Read_Text_File_Under (Import_Root (User), Latest));
         Dir   : constant String :=
           (if Stabbypossum_Account_Import_Helpers.Valid_Batch (Batch)
            then Batch_Directory (User, Batch) else "");
         Meta  : Stabbypossum_JSON.Value;
         Search : Stabbypossum_FS.Search_Type;
         Ent    : Ada.Directories.Directory_Entry_Type;
      begin
         if Dir = "" or else not Stabbypossum_FS.Exists (Dir) then
            return Result;
         end if;
         Meta := Stabbypossum_JSON.Read
           (Stabbypossum_FS.Read_Text_File_Under
              (Dir, Ada.Directories.Compose (Dir, Meta_Name)));
         Result.Exists := True;
         Result.Created := To_Unbounded_String
           (Stabbypossum_JSON.String_Field (Meta, "created"));
         Result.Accounts := Stabbypossum_JSON.Natural_Field (Meta, "accounts");
         Result.Not_Queued := Stabbypossum_JSON.Natural_Field (Meta, "not_queued");
         Result.Invalid_Count :=
           Stabbypossum_JSON.Natural_Field (Meta, "invalid_count");
         if Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Meta, "invalid"))
           = Stabbypossum_JSON.Array_Value
         then
            Result.Invalid := Stabbypossum_JSON.Field (Meta, "invalid");
         end if;

         Stabbypossum_FS.Start_Search
           (Search, Dir, "*",
            [Ada.Directories.Ordinary_File => True, others => False]);
         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Ent);
            declare
               File_Name : constant String := Ada.Directories.Simple_Name (Ent);
            begin
               if Ada.Strings.Fixed.Tail (File_Name, 3) = ".ok" then
                  Result.Imported := Result.Imported + 1;
               elsif Ada.Strings.Fixed.Tail (File_Name, 7) = ".failed" then
                  Result.Failed := Result.Failed + 1;
                  if Result.Failed <= Max_Listed then
                     declare
                        Text : constant String :=
                          Stabbypossum_FS.Read_Text_File_Under
                            (Dir, Ada.Directories.Full_Name (Ent));
                        Stop : constant Natural :=
                          Ada.Strings.Fixed.Index (Text, (1 => ASCII.LF));
                        Item : Stabbypossum_JSON.Value :=
                          Stabbypossum_JSON.Create_Object;
                     begin
                        Stabbypossum_JSON.Set_Field
                          (Item, "account",
                           (if Stop = 0 then Text
                            else Text (Text'First .. Stop - 1)));
                        Stabbypossum_JSON.Set_Field
                          (Item, "reason",
                           (if Stop = 0 then ""
                            else Stabbypossum_Account_Import_Helpers.Trimmed
                              (Text (Stop + 1 .. Text'Last))));
                        Stabbypossum_JSON.Append (Result.Failures, Item);
                     end;
                  end if;
               end if;
            end;
         end loop;
         Stabbypossum_FS.End_Search (Search);
      end;
      return Result;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "account-import.summary",
            Event   => "read-failed",
            Reason  => "batch-unreadable",
            File    => "src/storage/stabbypossum_account_lists.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("list", Name (Kind))
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,list,exception,retry");
         return Result;
   end Summary;

   function Import_Line
     (Config    : Stabbypossum_Server_Config.Server_Config;
      User      : Stabbypossum_Storage.User;
      Operation : String;
      Account   : String;
      Batch     : String) return Import_Outcome
   is
      Actor  : Unbounded_String;
      Reason : Unbounded_String;

      function Outcome_Of (Status : Integer) return Import_Outcome is
        (if Status in 400 .. 499 then Refused else Retry);

      --  What became of the line, for the settings page: the account on
      --  the first line of the file, and the reason on the second.
      function Record_Line (Outcome : Import_Outcome) return Import_Outcome is
         Dir  : constant String := Batch_Directory (User, Batch);
         Path : constant String :=
           Ada.Directories.Compose
             (Dir,
              GNAT.MD5.Digest (Operation & " " & Account)
              & (if Outcome = Imported then ".ok" else ".failed"));
      begin
         Stabbypossum_FS.Create_Path (Dir);
         if not Stabbypossum_FS.Write_Text_File_Under
           (Dir, Path, Account & ASCII.LF & To_String (Reason) & ASCII.LF)
         then
            Stabbypossum_Log.Error_XULF
              (Context => "account-import.worker",
               Event   => "result-write-failed",
               Reason  => "batch-result-not-written",
               File    => "src/storage/stabbypossum_account_lists.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("batch", Batch)
                 & Stabbypossum_Log.Field ("account", Account)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "uid,batch,account,retry");
            return Retry;
         end if;
         if Outcome = Refused then
            --  The account named in somebody's file does not exist, or
            --  its server says no: their data, not our failure, and
            --  counted on the page where they will read it.
            Stabbypossum_Log.Warn_XULF
              (Context => "account-import.worker",
               Event   => "line-refused",
               Reason  => To_String (Reason),
               File    => "src/storage/stabbypossum_account_lists.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("batch", Batch)
                 & Stabbypossum_Log.Field ("operation", Operation)
                 & Stabbypossum_Log.Field ("account", Account)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,batch,operation,account,retry");
         end if;
         return Outcome;
      end Record_Line;

      function Refuse (Why : String) return Import_Outcome is
      begin
         Reason := To_Unbounded_String (Why);
         return Record_Line (Refused);
      end Refuse;

      function Transient (Why : String) return Import_Outcome is
      begin
         Stabbypossum_Log.Warn_XULF
           (Context => "account-import.worker",
            Event   => "line-deferred",
            Reason  => Why,
            File    => "src/storage/stabbypossum_account_lists.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("batch", Batch)
              & Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field ("account", Account)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "uid,batch,operation,account,retry");
         return Retry;
      end Transient;
   begin
      if Account'Last = Positive'Last
        or else not Stabbypossum_Account_Import_Helpers.Valid_Operation
          (Operation)
        or else not Stabbypossum_Account_Import_Helpers.Valid_Account (Account)
      then
         return Refuse ("not an account");
      end if;

      if Stabbypossum_Account_Import_Helpers.Valid_Handle (Account) then
         declare
            Found  : Stabbypossum_Storage.Text;
            WF_UID : Stabbypossum_Storage.Text;
            Status : constant Integer :=
              Stabbypossum_S2S_HTTP.Webfinger_Request_Signed
                (Config, User,
                 Stabbypossum_Account_Import_Helpers.Handle (Account),
                 Found, WF_UID);
         begin
            if Status in 200 .. 299 and then To_String (Found) /= "" then
               Actor := Found;
            elsif Outcome_Of (Status) = Refused then
               return Refuse ("no such account");
            else
               return Transient ("webfinger-unreachable");
            end if;
         end;
      else
         Actor := To_Unbounded_String (Account);
      end if;

      declare
         Object : Stabbypossum_JSON.Value;
         Status : constant Integer :=
           Stabbypossum_S2S_HTTP.Actor_Request
             (Config, User, To_String (Actor), Object);
      begin
         if Status in 200 .. 299
           and then Stabbypossum_JSON.String_Field (Object, "id") /= ""
         then
            Actor := To_Unbounded_String
              (Stabbypossum_JSON.String_Field (Object, "id"));
         elsif Outcome_Of (Status) = Refused then
            return Refuse ("no such account");
         else
            return Transient ("actor-unreachable");
         end if;
      end;

      declare
         Real : constant String := To_String (Actor);
         Done : Boolean;
      begin
         if Operation in "block" | "mute" then
            --  Both Mastodon lists come in as "Antisocial" rows.
            Done := Stabbypossum_Queue.Block_Account
              (Config, User, Real,
               Reason => "Antisocial",
               Origin => Stabbypossum_Remote_Policy_Rows.Origin_Import);
         elsif Stabbypossum_Storage.Is_Blocked (User, Real) then
            return Refuse ("blocked");
         else
            --  "Show boosts" off is not a reason to slow anyone down:
            --  the follow is all that comes back.
            Done := Stabbypossum_Storage.Is_Following (User, Real)
              or else Stabbypossum_Queue.Follow_Actor (Config, User, Real);
         end if;
         if not Done then
            return Transient ("operation-failed");
         end if;
      end;
      return Record_Line (Imported);
   end Import_Line;

end Stabbypossum_Account_Lists;
