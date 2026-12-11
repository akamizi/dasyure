with Ada.Calendar.Formatting;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;

package body Stabbypossum_Delivery_Receipts is
   use type Ada.Calendar.Time;
   use type Stabbypossum_FS.Path_Probe_Status;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;

   package Name_Vectors is new Ada.Containers.Indefinite_Vectors
     (Positive, String);

   Since_Length : constant := 16;
   Suffix       : constant String := ".json";

   function State_Name (State : Receipt_State) return String is
     (case State is
        when Sending => "sending",
        when Rate    => "rate",
        when Tarpit  => "tarpit",
        when Retry   => "retry",
        when Sent    => "sent",
        when Failed  => "failed");

   function State_Of
     (Folder : Stabbypossum_Spool_Helpers.V2_Spool_State) return Receipt_State
   is
      use Stabbypossum_Spool_Helpers;
   begin
      case Folder is
         when V2_Rate                 => return Rate;
         when V2_Tarpit               => return Tarpit;
         when V2_Deferred_State | V2_Stalled => return Retry;
         when V2_Sent | V2_Delivered  => return Sent;
         when V2_Terminal             => return Failed;
         when others                  => return Sending;
      end case;
   end State_Of;

   function Since_Image (Since : Ada.Calendar.Time) return String is
      Image : constant String :=
        Ada.Calendar.Formatting.Image (Since, Time_Zone => 0);
      --  "YYYY-MM-DD HH:MM:SS"
      F : constant Positive := Image'First;
   begin
      return Image (F .. F + 3) & Image (F + 5 .. F + 6) & Image (F + 8 .. F + 9)
        & "T" & Image (F + 11 .. F + 12) & Image (F + 14 .. F + 15)
        & Image (F + 17 .. F + 18) & "Z";
   end Since_Image;

   function Receipt_Name
     (Inbox_MD5 : String;
      State     : Receipt_State;
      Since     : Ada.Calendar.Time) return String is
     (Inbox_MD5 & "_" & State_Name (State) & "_" & Since_Image (Since) & Suffix);

   procedure Parse_Name
     (Name      : String;
      Inbox_MD5 : out String;
      State     : out Receipt_State;
      Since     : out Ada.Calendar.Time;
      Valid     : out Boolean)
   is
      Shortest : constant Natural := 32 + 1 + 3 + 1 + Since_Length + Suffix'Length;
   begin
      Inbox_MD5 := [others => '0'];
      State := Sending;
      Since := Ada.Calendar.Time_Of (1970, 1, 1);
      Valid := False;
      if Name'Length < Shortest
        or else Name (Name'Last - Suffix'Length + 1 .. Name'Last) /= Suffix
        or else Name (Name'First + 32) /= '_'
      then
         return;
      end if;
      declare
         Stamp_Last  : constant Positive := Name'Last - Suffix'Length;
         Stamp_First : constant Positive := Stamp_Last - Since_Length + 1;
         Stamp       : constant String := Name (Stamp_First .. Stamp_Last);
         State_Text  : constant String :=
           Name (Name'First + 33 .. Stamp_First - 2);
         Found       : Boolean := False;
      begin
         if Name (Stamp_First - 1) /= '_' or else Stamp (Stamp'First + 8) /= 'T'
           or else Stamp (Stamp'Last) /= 'Z'
         then
            return;
         end if;
         for Each in Receipt_State loop
            if State_Name (Each) = State_Text then
               State := Each;
               Found := True;
            end if;
         end loop;
         if not Found then
            return;
         end if;
         declare
            S : constant String := Stamp;
            F : constant Positive := S'First;
         begin
            Since := Ada.Calendar.Formatting.Time_Of
              (Year      => Ada.Calendar.Year_Number'Value (S (F .. F + 3)),
               Month     => Ada.Calendar.Month_Number'Value (S (F + 4 .. F + 5)),
               Day       => Ada.Calendar.Day_Number'Value (S (F + 6 .. F + 7)),
               Hour      => Ada.Calendar.Formatting.Hour_Number'Value (S (F + 9 .. F + 10)),
               Minute    => Ada.Calendar.Formatting.Minute_Number'Value (S (F + 11 .. F + 12)),
               Second    => Ada.Calendar.Formatting.Second_Number'Value (S (F + 13 .. F + 14)),
               Time_Zone => 0);
         end;
         Inbox_MD5 := Name (Name'First .. Name'First + 31);
         Valid := True;
      end;
   exception
      when Constraint_Error | Ada.Calendar.Time_Error =>
         Valid := False;
   end Parse_Name;

   function Post_ID (Message : Stabbypossum_JSON.Value) return String is
      Kind : constant String :=
        (if Stabbypossum_JSON.Kind (Message) = Stabbypossum_JSON.Object_Value
         then Stabbypossum_JSON.String_Field (Message, "type") else "");
   begin
      if Kind = "Announce" then
         return Stabbypossum_JSON.String_Field (Message, "id");
      elsif Kind = "Create" and then Stabbypossum_JSON.Has_Field (Message, "object") then
         declare
            Object : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Field (Message, "object");
         begin
            case Stabbypossum_JSON.Kind (Object) is
               when Stabbypossum_JSON.String_Value =>
                  return Stabbypossum_JSON.As_String (Object);
               when Stabbypossum_JSON.Object_Value =>
                  return Stabbypossum_JSON.String_Field (Object, "id");
               when others =>
                  return "";
            end case;
         end;
      end if;
      return "";
   end Post_ID;

   --  A UID is one name under user/: nothing that climbs out of it.
   function Safe_UID (UID : String) return Boolean is
     (UID /= "" and then UID /= "." and then UID /= ".."
      and then Ada.Strings.Fixed.Index (UID, "/") = 0);

   function Safe_MD5 (Text : String) return Boolean is
     (Text'Length = 32
      and then (for all C of Text => C in '0' .. '9' | 'a' .. 'f'));

   function User_Root (Base, UID : String) return String is
     (Ada.Directories.Compose (Ada.Directories.Compose (Base, "user"), UID));

   function Receipts_Root (Base, UID : String) return String is
     (Ada.Directories.Compose (User_Root (Base, UID), "receipts-v1"));

   function Post_Folder (Base, UID, Post_MD5 : String) return String is
     (Ada.Directories.Compose (Receipts_Root (Base, UID), Post_MD5));

   function Host_Of (URL : String) return String is
      Scheme : constant Natural := Ada.Strings.Fixed.Index (URL, "://");
   begin
      if Scheme = 0 then
         return "";
      end if;
      declare
         Rest  : constant String := URL (Scheme + 3 .. URL'Last);
         Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      begin
         return (if Slash = 0 then Rest else Rest (Rest'First .. Slash - 1));
      end;
   end Host_Of;

   procedure Log_Failure (Event, UID, Post, Detail : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "delivery.receipts",
         Event   => Event,
         Reason  => "receipt-not-written",
         File    => "src/storage/stabbypossum_delivery_receipts.adb",
         Line    => 1,
         Site    => "xulf-3b7d2e91-5c48-4f0a-9e16-a8c4d7f2b053",
         Extra   =>
           Stabbypossum_Log.Field ("uid", UID)
           & Stabbypossum_Log.Field ("post", Post)
           & Stabbypossum_Log.Field ("detail", Detail)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "uid,post,detail,retry");
   end Log_Failure;

   --  The names in Folder, or none when it is not there.
   function Names (Root, Folder : String; Listed : out Boolean)
     return Name_Vectors.Vector
   is
      Result : Name_Vectors.Vector;

      procedure Take (Name : String) is
      begin
         Result.Append (Name);
      end Take;
   begin
      case Stabbypossum_FS.Probe_Path_Under (Root, Folder) is
         when Stabbypossum_FS.Probe_Missing =>
            Listed := True;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Listed := False;
         when Stabbypossum_FS.Probe_Present =>
            Listed := Stabbypossum_FS.Scan_Names_Under (Folder, Take'Access);
      end case;
      return Result;
   end Names;

   --  One try.  Two deliveries to one inbox (two recipients behind a
   --  shared inbox) note the same receipt at once, and the one that lists
   --  second can find the file it would rename already renamed: False
   --  then, and only Last says so at ERROR.
   function Try_Note
     (Base, UID, Post_ID, Inbox : String;
      State                     : Receipt_State;
      Now                       : Ada.Calendar.Time;
      Last                      : Boolean) return Boolean
   is
      Inbox_MD5 : constant String := GNAT.MD5.Digest (Inbox);
      Root      : constant String := User_Root (Base, UID);
      Folder    : constant String :=
        Post_Folder (Base, UID, GNAT.MD5.Digest (Post_ID));
      Target    : constant String :=
        Ada.Directories.Compose (Folder, Receipt_Name (Inbox_MD5, State, Now));
      Listed    : Boolean;
      Present   : Name_Vectors.Vector;
      Mine      : Name_Vectors.Vector;
      Done      : Boolean := False;
   begin
      if not Safe_UID (UID) or else Post_ID = "" or else Inbox = "" then
         return True;
      end if;
      Present := Names (Root, Folder, Listed);
      if not Listed then
         if Last then
            Log_Failure ("list-failed", UID, Post_ID, Folder);
         end if;
         return False;
      end if;
      for Name of Present loop
         if Name'Length > 33 and then Name (Name'First .. Name'First + 32) = Inbox_MD5 & "_"
         then
            Mine.Append (Name);
         end if;
      end loop;

      --  The receipt already says it, or Sending would hide a Retry.
      for Name of Mine loop
         declare
            Old_MD5 : String (1 .. 32);
            Old     : Receipt_State;
            Since   : Ada.Calendar.Time;
            Valid   : Boolean;
         begin
            Parse_Name (Name, Old_MD5, Old, Since, Valid);
            if Valid and then (Old = State or else (State = Sending and then Old = Retry))
            then
               return True;
            end if;
         end;
      end loop;

      if Mine.Is_Empty then
         declare
            Content : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
         begin
            Stabbypossum_JSON.Set_Field (Content, "inbox", Inbox);
            Stabbypossum_JSON.Set_Field (Content, "host", Host_Of (Inbox));
            Done := Stabbypossum_FS.Create_Path_Under (Root, Folder)
              and then Stabbypossum_FS.Write_Text_File_Under
                (Root, Target, Stabbypossum_JSON.Write (Content) & ASCII.LF);
         end;
      else
         Done := Stabbypossum_FS.Rename_Under
           (Root, Ada.Directories.Compose (Folder, Mine.First_Element), Target);
         --  Two receipts for one inbox is a crash left between two
         --  renames: the one just renamed stays.
         for Index in Mine.First_Index + 1 .. Mine.Last_Index loop
            if not Stabbypossum_FS.Delete_File_Under
              (Root, Ada.Directories.Compose (Folder, Mine (Index)))
            then
               Log_Failure ("extra-not-removed", UID, Post_ID, Mine (Index));
            end if;
         end loop;
      end if;
      if not Done and then Last then
         Log_Failure ("write-failed", UID, Post_ID, Target);
      end if;
      return Done;
   exception
      when Error : others =>
         if Last then
            Log_Failure ("note-failed", UID, Post_ID,
                         Ada.Exceptions.Exception_Name (Error));
         end if;
         return False;
   end Try_Note;

   procedure Note
     (Base, UID, Post_ID, Inbox : String;
      State                     : Receipt_State;
      Now                       : Ada.Calendar.Time := Ada.Calendar.Clock) is
   begin
      if not Try_Note (Base, UID, Post_ID, Inbox, State, Now, Last => False)
      then
         --  A race with the other writer: listed again, it is tried once
         --  more, and only that failure is an error.
         Stabbypossum_Log.Debug_XULF
           (Context => "delivery.receipts",
            Event   => "note-raced",
            Reason  => "listed-again",
            File    => "src/storage/stabbypossum_delivery_receipts.adb",
            Line    => 1,
            Site    => "xulf-14ad930e-4e74-40f2-b105-2ae0e1543b7a",
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("post", Post_ID)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "uid,post,retry");
         if not Try_Note (Base, UID, Post_ID, Inbox, State, Now, Last => True)
         then
            null;
         end if;
      end if;
   end Note;

   procedure Follow
     (Base     : String;
      Folder   : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Queue_ID : String;
      Payload  : String)
   is
      package V2 renames Stabbypossum_Spool_Envelope.V2;
      Decoded : V2.Decoded_Envelope;
      Status  : V2.Envelope_Status;
   begin
      --  Most controls are not deliveries: they are told apart by a look
      --  at the text before anything is decoded.
      if Ada.Strings.Fixed.Index (Payload, """output""") = 0 then
         return;
      end if;
      V2.Decode (Payload, Folder, Queue_ID, Decoded, Status);
      if Status /= V2.Envelope_OK
        or else V2.Kind (Decoded) /= Stabbypossum_Spool_Envelope_Helpers.Output_Job
      then
         return;
      end if;
      declare
         Data : constant Stabbypossum_JSON.Value := V2.Data (Decoded);
      begin
         if not Stabbypossum_JSON.Has_Field (Data, "message") then
            return;
         end if;
         declare
            Post : constant String :=
              Post_ID (Stabbypossum_JSON.Field (Data, "message"));
         begin
            if Post /= "" then
               Note (Base, V2.UID (Decoded), Post,
                     Stabbypossum_JSON.String_Field (Data, "inbox"),
                     State_Of (Folder));
            end if;
         end;
      end;
   exception
      when Error : others =>
         Log_Failure ("follow-failed", "", Queue_ID,
                      Ada.Exceptions.Exception_Name (Error));
   end Follow;

   function Count
     (Base, UID, Post_MD5 : String;
      Found               : out Boolean) return State_Counts
   is
      Result : State_Counts := [others => 0];
      Listed : Boolean;
   begin
      Found := False;
      if not Safe_UID (UID) or else not Safe_MD5 (Post_MD5) then
         return Result;
      end if;
      for Name of Names (User_Root (Base, UID), Post_Folder (Base, UID, Post_MD5), Listed)
      loop
         declare
            Inbox_MD5 : String (1 .. 32);
            State     : Receipt_State;
            Since     : Ada.Calendar.Time;
            Valid     : Boolean;
         begin
            Parse_Name (Name, Inbox_MD5, State, Since, Valid);
            if Valid then
               Result (State) := Result (State) + 1;
               Found := True;
            end if;
         end;
      end loop;
      return Result;
   end Count;

   function Colour (Counts : State_Counts) return String is
      Total : Natural := 0;
   begin
      for N of Counts loop
         Total := Total + N;
      end loop;
      declare
         Done : constant Natural := Counts (Sent);
         Base : constant Natural := Total - Counts (Failed);
      begin
         --  The share sent among the inboxes that can still get it: an
         --  inbox that failed for good does not count.  Grey until one
         --  copy has an outcome; red when every copy failed.
         if Total = 0 then
            return "";
         elsif Done = 0 and then Counts (Failed) = 0 then
            return "grey";
         elsif Base = 0 then
            return "red";
         elsif Done * 10 > Base * 9 then
            return "green";
         elsif Done * 4 >= Base * 3 then
            return "yellow";
         elsif Done * 2 >= Base then
            return "purple";
         elsif Done * 10 >= Base * 3 then
            return "orange";
         elsif Done * 10 >= Base then
            return "blue";
         else
            return "red";
         end if;
      end;
   end Colour;

   function Deliveries_JSON (Counts : State_Counts) return String is
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
   begin
      for State in Receipt_State loop
         Stabbypossum_JSON.Set_Field (Result, State_Name (State), Counts (State));
      end loop;
      Stabbypossum_JSON.Set_Field (Result, "colour", Colour (Counts));
      return Stabbypossum_JSON.Write (Result);
   end Deliveries_JSON;

   procedure Remove (Base, UID, Post_MD5 : String) is
      Folder : constant String := Post_Folder (Base, UID, Post_MD5);
   begin
      if Safe_UID (UID) and then Safe_MD5 (Post_MD5)
        and then Stabbypossum_FS.Probe_Path_Under (User_Root (Base, UID), Folder)
          = Stabbypossum_FS.Probe_Present
      then
         Stabbypossum_FS.Delete_Tree (Folder);
      end if;
   exception
      when Error : others =>
         Log_Failure ("remove-failed", UID, Post_MD5,
                      Ada.Exceptions.Exception_Name (Error));
   end Remove;

   procedure Expire
     (Base, UID : String;
      Days      : Positive;
      Now       : Ada.Calendar.Time := Ada.Calendar.Clock)
   is
      Root   : constant String := User_Root (Base, UID);
      Limit  : constant Ada.Calendar.Time := Now - Duration (Days) * 86_400.0;
      Listed : Boolean;
   begin
      if not Safe_UID (UID) then
         return;
      end if;
      for Post_MD5 of Names (Root, Receipts_Root (Base, UID), Listed) loop
         if Safe_MD5 (Post_MD5) then
            declare
               Newest : Ada.Calendar.Time := Ada.Calendar.Time_Of (1970, 1, 1);
               Inner  : Boolean;
            begin
               for Name of Names (Root, Post_Folder (Base, UID, Post_MD5), Inner) loop
                  declare
                     Inbox_MD5 : String (1 .. 32);
                     State     : Receipt_State;
                     Since     : Ada.Calendar.Time;
                     Valid     : Boolean;
                  begin
                     Parse_Name (Name, Inbox_MD5, State, Since, Valid);
                     if Valid and then Since > Newest then
                        Newest := Since;
                     end if;
                  end;
               end loop;
               if Inner and then Newest < Limit then
                  Remove (Base, UID, Post_MD5);
               end if;
            end;
         end if;
      end loop;
   exception
      when Error : others =>
         Log_Failure ("expire-failed", UID, "",
                      Ada.Exceptions.Exception_Name (Error));
   end Expire;

end Stabbypossum_Delivery_Receipts;
