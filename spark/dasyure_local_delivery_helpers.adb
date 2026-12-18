package body Dasyure_Local_Delivery_Helpers
  with SPARK_Mode
is
   function Head_Page_ID
     (Previous_ID, Newest_Key : Page_Order_Key) return Page_Order_Key is
     (if Order_Key_Is_Later (Newest_Key, Previous_ID)
      then Newest_Key else Previous_ID);

   function Page_Receives_New_Key
     (Key, Oldest_Key, Next_Page_ID : String) return Boolean is
     (Key >= Oldest_Key or else Next_Page_ID = "" or else Key > Next_Page_ID);

   function Timeline_Name (Timeline : Timeline_Kind) return String is
   begin
      case Timeline is
         when Federated_Timeline =>
            return "federated";
         when Home_Timeline =>
            return "home";
         when Notifications_Timeline =>
            return "notifications";
         when Groups_Timeline =>
            return "groups";
         when Authored_Timeline =>
            return "authored";
      end case;
   end Timeline_Name;

   function Projection_Name (Kind : Projection_Kind) return String is
   begin
      case Kind is
         when Status_Projection =>
            return "status";
         when Notification_Projection =>
            return "notification";
      end case;
   end Projection_Name;

   function Operation_Name (Operation : Mutation_Operation) return String is
   begin
      case Operation is
         when Upsert_Operation =>
            return "upsert";
         when Delete_Operation =>
            return "delete";
      end case;
   end Operation_Name;

   function Resolution_Name (Mode : Resolution_Mode) return String is
   begin
      case Mode is
         when Explicit_Resolution => return "explicit";
         when Existing_Resolution => return "existing";
         when Object_Resolution   => return "object";
      end case;
   end Resolution_Name;

   function Valid_Resolution_Name (Name : String) return Boolean is
     (Name = "existing" or else Name = "object");

   function Resolution_From_Name (Name : String) return Resolution_Mode is
   begin
      if Name = "existing" then
         return Existing_Resolution;
      elsif Name = "object" then
         return Object_Resolution;
      else
         return Explicit_Resolution;
      end if;
   end Resolution_From_Name;

   function Counter_Name (Kind : Counter_Delta_Kind) return String is
   begin
      case Kind is
         when No_Counter    => return "none";
         when Add_Star      => return "add-star";
         when Remove_Star   => return "remove-star";
         when Add_Reblog    => return "add-reblog";
         when Remove_Reblog => return "remove-reblog";
         when Add_Reply     => return "add-reply";
         when Remove_Reply  => return "remove-reply";
         when Add_Dislike    => return "add-dislike";
         when Remove_Dislike => return "remove-dislike";
      end case;
   end Counter_Name;

   function Counter_From_Name (Name : String) return Counter_Delta_Kind is
   begin
      if Name = "add-star" then
         return Add_Star;
      elsif Name = "remove-star" then
         return Remove_Star;
      elsif Name = "add-reblog" then
         return Add_Reblog;
      elsif Name = "remove-reblog" then
         return Remove_Reblog;
      elsif Name = "add-reply" then
         return Add_Reply;
      elsif Name = "remove-reply" then
         return Remove_Reply;
      elsif Name = "add-dislike" then
         return Add_Dislike;
      elsif Name = "remove-dislike" then
         return Remove_Dislike;
      else
         return No_Counter;
      end if;
   end Counter_From_Name;

   function Counter_Adds (Kind : Counter_Delta_Kind) return Boolean is
     (Kind in Add_Star | Add_Reblog | Add_Reply | Add_Dislike);

   function Counter_Array_Name (Kind : Counter_Delta_Kind) return String is
   begin
      case Kind is
         when Add_Star | Remove_Star     => return "instance_starred_by";
         when Add_Reblog | Remove_Reblog => return "instance_reblogged_by";
         when Add_Reply | Remove_Reply   => return "instance_replies";
         when Add_Dislike | Remove_Dislike =>
            return "instance_disliked_by";
         when No_Counter                 => return "instance_replies";
      end case;
   end Counter_Array_Name;

   function Counter_Count_Name (Kind : Counter_Delta_Kind) return String is
   begin
      case Kind is
         when Add_Star | Remove_Star     => return "favourites_count";
         when Add_Reblog | Remove_Reblog => return "reblogs_count";
         when Add_Reply | Remove_Reply   => return "replies_count";
         when Add_Dislike | Remove_Dislike => return "dislikes_count";
         when No_Counter                 => return "replies_count";
      end case;
   end Counter_Count_Name;

   function Decide_Merge
     (Kind    : Counter_Delta_Kind;
      Present : Boolean;
      Members : Natural) return Merge_Action
   is
   begin
      if Counter_Adds (Kind) then
         if Present or else Members >= Max_Counter_Members then
            return Keep_Members;
         end if;
         return Insert_Member;
      elsif Present then
         return Erase_Member;
      else
         return Keep_Members;
      end if;
   end Decide_Merge;

   function Members_After
     (Members : Natural;
      Action  : Merge_Action) return Natural
   is
   begin
      case Action is
         when Insert_Member => return Members + 1;
         when Erase_Member  => return Members - 1;
         when Keep_Members  => return Members;
      end case;
   end Members_After;

   function Valid_Order_Key (Value : String) return Boolean is
   begin
      if Value'Length /= Order_Key_Length then
         return False;
      end if;

      declare
         First : constant Positive := Value'First;
      begin
         if Value (First + 16) /= '-' then
            return False;
         end if;

         for Index in First .. First + 15 loop
            if Value (Index) not in '0' .. '9' then
               return False;
            end if;
            pragma Loop_Invariant
              (for all Checked in First .. Index =>
                 Value (Checked) in '0' .. '9');
         end loop;

         for Index in First + 17 .. First + 19 loop
            if Value (Index) not in '0' .. '9' | 'A' .. 'F' then
               return False;
            end if;
            pragma Loop_Invariant
              (for all Checked in First + 17 .. Index =>
                 Value (Checked) in '0' .. '9' | 'A' .. 'F');
         end loop;
      end;

      return True;
   end Valid_Order_Key;

   function Order_Key_Is_Later (Left, Right : String) return Boolean is
      Left_ID : constant Dasyure_Spool_Helpers.V2_Queue_ID_Metadata :=
        Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Left);
      Right_ID : constant Dasyure_Spool_Helpers.V2_Queue_ID_Metadata :=
        Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Right);
   begin
      return Dasyure_Spool_Helpers.V2_ID_Is_Later (Left_ID, Right_ID);
   end Order_Key_Is_Later;

   function Successor_Order_Key (Value : String) return String is
      Previous : constant Dasyure_Spool_Helpers.V2_Queue_ID_Metadata :=
        Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Value);
   begin
      if not Previous.Valid then
         return "";
      elsif Previous.Sequence < Dasyure_Spool_Helpers.V2_Sequence_Max then
         return Dasyure_Spool_Helpers.V2_Queue_ID
           (Previous.Timestamp_Us, Previous.Sequence + 1);
      elsif Previous.Timestamp_Us <
        Dasyure_Spool_Helpers.V2_Timestamp_Max
      then
         return Dasyure_Spool_Helpers.V2_Queue_ID
           (Previous.Timestamp_Us + 1, 0);
      else
         return "";
      end if;
   end Successor_Order_Key;

   function Select_Reservation_Key
     (Candidate    : String;
      Frontier     : String;
      Has_Frontier : Boolean) return String
   is
   begin
      if not Has_Frontier
        or else Order_Key_Is_Later (Candidate, Frontier)
      then
         return Candidate;
      end if;
      return Successor_Order_Key (Frontier);
   end Select_Reservation_Key;

   function Valid_Revision (Value : String) return Boolean is
   begin
      return Value'Length = Revision_Length
        and then
          (for all Ch of Value =>
             Ch in '0' .. '9' or else Ch in 'a' .. 'f');
   end Valid_Revision;

   function Valid_Owner
     (Timeline : Timeline_Kind;
      Owner    : String) return Boolean
   is
   begin
      if Timeline = Federated_Timeline then
         return Owner = "";
      end if;
      return Owner'Length in 1 .. Max_Owner_Bytes;
   end Valid_Owner;

   function Timeline_Allows_Projection
     (Timeline   : Timeline_Kind;
      Projection : Projection_Kind) return Boolean
   is
   begin
      if Timeline = Notifications_Timeline then
         return Projection = Notification_Projection;
      end if;
      return Projection = Status_Projection;
   end Timeline_Allows_Projection;

   function Mutation_Shape_Valid
     (Operation           : Mutation_Operation;
      Timeline            : Timeline_Kind;
      Projection          : Projection_Kind;
      Entry_Key           : String;
      Mutation_Key        : String;
      Entry_ID_Length     : Natural;
      Object_ID_Length    : Natural;
      Revision            : String;
      Projection_Is_Object : Boolean;
      Projection_Is_Empty : Boolean;
      Projection_Bytes    : Natural;
      Counter_Kind        : Counter_Delta_Kind := No_Counter;
      Counter_Value_Length : Natural := 0;
      Resolution          : Resolution_Mode := Explicit_Resolution) return Boolean
   is
   begin
      if not Valid_Order_Key (Entry_Key)
        or else not Valid_Order_Key (Mutation_Key)
        or else Entry_ID_Length not in 1 .. Max_Identity_Bytes
        or else Object_ID_Length not in 1 .. Max_Identity_Bytes
        or else not Projection_Is_Object
        or else Projection_Bytes > Max_Projection_Bytes
        or else not Timeline_Allows_Projection (Timeline, Projection)
        or else (Resolution = Existing_Resolution
                 and then Operation /= Delete_Operation)
        or else (Resolution = Object_Resolution
                 and then Counter_Kind = No_Counter)
      then
         return False;
      end if;

      if Counter_Kind /= No_Counter then
         --  A delta edits a status entry already in the page: it is an
         --  upsert without a projection of its own.  As published it has no
         --  revision; the durable record written after the merge preserves
         --  the source revision of the entry it edited.
         return Operation = Upsert_Operation
           and then Projection = Status_Projection
           and then (Revision'Length = 0 or else Valid_Revision (Revision))
           and then Projection_Is_Empty
           and then Counter_Value_Length in 1 .. Max_Identity_Bytes
           and then Resolution /= Existing_Resolution;
      end if;

      case Operation is
         when Upsert_Operation =>
            return Valid_Revision (Revision) and then not Projection_Is_Empty;
         when Delete_Operation =>
            return Revision = "" and then Projection_Is_Empty;
      end case;
   end Mutation_Shape_Valid;

   function Decide_Mutation
     (Existing            : Boolean;
      Existing_Operation  : Mutation_Operation;
      Existing_Key        : String;
      Existing_Revision   : String;
      Incoming_Operation  : Mutation_Operation;
      Incoming_Key        : String;
      Incoming_Revision   : String) return Mutation_Decision
   is
   begin
      if not Existing then
         return Apply_Mutation;
      elsif Order_Key_Is_Later (Existing_Key, Incoming_Key) then
         return Acknowledge_Stale;
      elsif Order_Key_Is_Later (Incoming_Key, Existing_Key) then
         return Apply_Mutation;
      elsif Incoming_Operation = Existing_Operation
        and then Incoming_Revision = Existing_Revision
      then
         return Acknowledge_Replay;
      else
         return Reject_Conflict;
      end if;
   end Decide_Mutation;

   function Decide_Identity_Binding
     (Existing              : Boolean;
      Existing_Entry_Key    : String;
      Existing_Object_ID    : String;
      Existing_Mutation_Key : String;
      Incoming_Entry_Key    : String;
      Incoming_Object_ID    : String;
      Incoming_Mutation_Key : String) return Identity_Binding_Decision
   is
   begin
      if not Existing then
         return Admit_Identity;
      elsif Existing_Object_ID /= Incoming_Object_ID then
         return Reject_Identity_Conflict;
      elsif Existing_Entry_Key = Incoming_Entry_Key then
         return Admit_Identity;
      elsif Order_Key_Is_Later
        (Existing_Mutation_Key, Incoming_Mutation_Key)
      then
         return Acknowledge_Stale_Identity;
      else
         return Reject_Identity_Conflict;
      end if;
   end Decide_Identity_Binding;

   function Capacity_For_Insert
     (Item_Count         : Natural;
      Current_Page_Bytes : Natural;
      New_Item_Bytes     : Natural) return Capacity_Decision
   is
   begin
      if New_Item_Bytes > Max_Projection_Bytes
        or else New_Item_Bytes > Max_Page_Bytes
      then
         return Item_Too_Large;
      elsif Item_Count >= Max_Items_Per_Page
        or else Current_Page_Bytes > Max_Page_Bytes
        or else New_Item_Bytes > Max_Page_Bytes - Current_Page_Bytes
      then
         return Rotate_Before_Insert;
      else
         return Item_Fits;
      end if;
   end Capacity_For_Insert;

   function Replacement_Fits
     (Current_Page_Bytes : Natural;
      Old_Item_Bytes     : Natural;
      New_Item_Bytes     : Natural) return Boolean
   is
   begin
      if Current_Page_Bytes > Max_Page_Bytes
        or else Old_Item_Bytes > Current_Page_Bytes
        or else New_Item_Bytes > Max_Page_Bytes
      then
         return False;
      end if;
      return New_Item_Bytes <=
        Max_Page_Bytes - (Current_Page_Bytes - Old_Item_Bytes);
   end Replacement_Fits;

   function Valid_Window_Limit (Limit : Natural) return Boolean is
   begin
      return Limit in 1 .. Max_Window_Items;
   end Valid_Window_Limit;

   function Valid_Cursor_Shape
     (Timeline        : Timeline_Kind;
      Owner           : String;
      Before_Key      : String;
      Page_Hint       : String) return Boolean
   is
   begin
      return Valid_Owner (Timeline, Owner)
        and then
          (Before_Key = "" or else Valid_Order_Key (Before_Key))
        and then
          (Page_Hint = "" or else Valid_Order_Key (Page_Hint))
        and then (Before_Key /= "" or else Page_Hint = "");
   end Valid_Cursor_Shape;

   function Page_Read_Budget (Limit : Positive) return Positive is
   begin
      return Positive
        ((Limit + Max_Items_Per_Page - 1) / Max_Items_Per_Page + 1);
   end Page_Read_Budget;

   function Constant_Time_Equal (Left, Right : String) return Boolean is
      Difference : Boolean := False;
   begin
      if Left'Length /= Right'Length then
         return False;
      elsif Left'Length = 0 then
         return True;
      end if;

      for Offset in 0 .. Left'Length - 1 loop
         Difference := Difference or
           Left (Left'First + Offset) /= Right (Right'First + Offset);
         pragma Loop_Invariant
           ((not Difference) =
              (Left (Left'First .. Left'First + Offset) =
                 Right (Right'First .. Right'First + Offset)));
      end loop;
      return not Difference;
   end Constant_Time_Equal;

   function Classify_Recovery_File
     (Name     : String;
      In_Pages : Boolean) return Recovery_File_Kind
   is
      Page_Prefix : constant String := "page-";
      JSON_Suffix : constant String := ".json";
      Temp_Suffix : constant String := ".tmp";

      function Has_Prefix (Value, Prefix : String) return Boolean is
      begin
         if Value'Length < Prefix'Length then
            return False;
         end if;
         declare
            Normalized_Value : constant String (1 .. Value'Length) := Value;
            Normalized_Prefix : constant String (1 .. Prefix'Length) := Prefix;
         begin
            return Normalized_Value (1 .. Prefix'Length) = Normalized_Prefix;
         end;
      end Has_Prefix;

      function Has_Suffix (Value, Suffix : String) return Boolean is
      begin
         if Suffix'Length = 0 then
            return True;
         elsif Value'Length < Suffix'Length then
            return False;
         end if;
         declare
            Normalized_Value : constant String (1 .. Value'Length) := Value;
            Normalized_Suffix : constant String (1 .. Suffix'Length) := Suffix;
         begin
            return Normalized_Value
              (Value'Length - (Suffix'Length - 1) .. Value'Length) =
                Normalized_Suffix;
         end;
      end Has_Suffix;

      function Page_Name (Value : String) return Boolean is
      begin
         if Value'Length /=
           Page_Prefix'Length + Order_Key_Length + JSON_Suffix'Length
           or else not Has_Prefix (Value, Page_Prefix)
           or else not Has_Suffix (Value, JSON_Suffix)
         then
            return False;
         end if;
         return Valid_Order_Key
           (Value
              (Value'First + Page_Prefix'Length ..
               Value'Last - JSON_Suffix'Length));
      end Page_Name;
   begin
      if not In_Pages then
         if Name = "head.json" then
            return Recovery_Head;
         elsif Name = "watermark.json" then
            return Recovery_Watermark;
         elsif Name = "head.json.tmp" or else Name = "watermark.json.tmp" then
            return Recovery_Temporary;
         else
            return Recovery_Unknown;
         end if;
      elsif Page_Name (Name) then
         return Recovery_Page;
      elsif Has_Suffix (Name, Temp_Suffix)
        and then Name'Length > Temp_Suffix'Length
        and then Page_Name
          (Name (Name'First .. Name'Last - Temp_Suffix'Length))
      then
         return Recovery_Temporary;
      else
         return Recovery_Unknown;
      end if;
   end Classify_Recovery_File;

   function Classify_Journal_File (Name : String) return Journal_File_Kind
   is
      Prefix      : constant String := "mutation-";
      JSON_Suffix : constant String := ".json";
      Temp_Suffix : constant String := ".tmp";

      function Has_Suffix (Value, Suffix : String) return Boolean is
      begin
         if Suffix'Length = 0 then
            return True;
         elsif Value'Length < Suffix'Length then
            return False;
         end if;
         declare
            Normalized_Value : constant String (1 .. Value'Length) := Value;
            Normalized_Suffix : constant String (1 .. Suffix'Length) := Suffix;
         begin
            return Normalized_Value
              (Value'Length - (Suffix'Length - 1) .. Value'Length) =
                Normalized_Suffix;
         end;
      end Has_Suffix;

      function Is_Hex (Value : String) return Boolean is
      begin
         if Value'Length /= Revision_Length then
            return False;
         end if;
         for Ch of Value loop
            if Ch not in '0' .. '9' | 'A' .. 'F' | 'a' .. 'f' then
               return False;
            end if;
         end loop;
         return True;
      end Is_Hex;

      function Is_Record (Value : String) return Boolean is
         Expected : constant Positive :=
           Prefix'Length + Order_Key_Length + 1
           + Revision_Length + JSON_Suffix'Length;
      begin
         if Value'Length /= Expected then
            return False;
         end if;
         declare
            Normalized : constant String (1 .. Expected) := Value;
            Key_First  : constant Positive := Prefix'Length + 1;
            Key_Last   : constant Positive :=
              Key_First + Order_Key_Length - 1;
            Hash_First : constant Positive := Key_Last + 2;
            Hash_Last  : constant Positive :=
              Hash_First + Revision_Length - 1;
         begin
            return Normalized (1 .. Prefix'Length) = Prefix
              and then Normalized (Key_Last + 1) = '-'
              and then Normalized (Hash_Last + 1 .. Expected) = JSON_Suffix
              and then Valid_Order_Key (Normalized (Key_First .. Key_Last))
              and then Is_Hex (Normalized (Hash_First .. Hash_Last));
         end;
      end Is_Record;
   begin
      if Is_Record (Name) then
         return Journal_Record;
      elsif Has_Suffix (Name, Temp_Suffix)
        and then Name'Length > Temp_Suffix'Length
        and then Is_Record
          (Name (Name'First .. Name'Last - Temp_Suffix'Length))
      then
         return Journal_Temporary;
      else
         return Journal_Unknown;
      end if;
   end Classify_Journal_File;

end Dasyure_Local_Delivery_Helpers;
