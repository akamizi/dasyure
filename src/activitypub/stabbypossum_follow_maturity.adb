with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Unbounded;


with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;

package body Stabbypossum_Follow_Maturity is
   use type Stabbypossum_JSON.Value_Kind;
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;
   use type Stabbypossum_Follow_Maturity_Helpers.Fetch_Disposition;
   use type Stabbypossum_Follow_Maturity_Helpers.Maturity_Decision;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   function Evaluate
     (Config       : Stabbypossum_Server_Config.Server_Config;
      User         : Stabbypossum_Storage.User;
      Actor        : String;
      Actor_Object : Stabbypossum_JSON.Value) return Evaluation_Result
   is
      use Stabbypossum_Follow_Maturity_Helpers;

      Result            : Evaluation_Result;
      Count             : Authored_Post_Count := 0;
      Pending_URLs      : String_Vectors.Vector;
      Seen_URLs         : String_Vectors.Vector;
      Seen_Object_IDs   : String_Vectors.Vector;
      Next_URL          : Positive := 1;
      Had_Transient     : Boolean := False;


      function Field_Value (Object : Stabbypossum_JSON.Value; Name : String) return Stabbypossum_JSON.Value
        renames Stabbypossum_JSON.Optional_Field;

      function Contains
        (Values : String_Vectors.Vector; Value : String) return Boolean
      is
      begin
         for Item of Values loop
            if Item = Value then
               return True;
            end if;
         end loop;
         return False;
      end Contains;

      function Attribution (Object : Stabbypossum_JSON.Value) return String is
         Value : constant Stabbypossum_JSON.Value := Field_Value (Object, "attributedTo");
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
            return String'(Stabbypossum_JSON.Get (Value));
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value then
            return String_Field (Value, "id");
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Array_Value then
            declare
               Values : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Value);
            begin
               for Index in 1 .. Length (Values) loop
                  declare
                     Item : constant Stabbypossum_JSON.Value := Get (Values, Index);
                     ID   : constant String :=
                       (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                        then String'(Stabbypossum_JSON.Get (Item))
                        elsif Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value
                        then String_Field (Item, "id")
                        else "");
                  begin
                     if ID = Actor then
                        return ID;
                     end if;
                  end;
               end loop;
            end;
         end if;
         return "";
      end Attribution;

      function Activity_Actor (Activity : Stabbypossum_JSON.Value) return String is
         Value : constant Stabbypossum_JSON.Value := Field_Value (Activity, "actor");
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
            return String'(Stabbypossum_JSON.Get (Value));
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value then
            return String_Field (Value, "id");
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Array_Value then
            declare
               Values : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Value);
            begin
               for Index in 1 .. Length (Values) loop
                  declare
                     Item : constant Stabbypossum_JSON.Value := Get (Values, Index);
                     ID   : constant String :=
                       (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                        then String'(Stabbypossum_JSON.Get (Item))
                        elsif Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value
                        then String_Field (Item, "id")
                        else "");
                  begin
                     if ID = Actor then
                        return ID;
                     end if;
                  end;
               end loop;
            end;
         end if;
         return "";
      end Activity_Actor;

      procedure Remember_URL (URL : String) is
      begin
         if URL /= ""
           and then URL'Length <= 8_192
           and then not Contains (Seen_URLs, URL)
           and then Natural (Pending_URLs.Length) < Max_Linked_Fetches
         then
            Seen_URLs.Append (URL);
            Pending_URLs.Append (URL);
         end if;
      end Remember_URL;

      procedure Observe_Status (Status : Integer) is
      begin
         Result.Last_Status := Status;
         if Classify_Status (Status) = Fetch_Transient_Failure then
            Had_Transient := True;
         end if;
      end Observe_Status;

      procedure Process_Document (Document : Stabbypossum_JSON.Value);

      procedure Process_Activity (Activity : Stabbypossum_JSON.Value) is
         Object_Value : Stabbypossum_JSON.Value := Field_Value (Activity, "object");
         Status       : Integer := 0;
      begin
         if Count = Required_Authored_Posts
           or else Result.Activities_Checked >= Max_Activities_Checked
           or else Stabbypossum_JSON.Kind (Activity) /= Stabbypossum_JSON.Object_Value
         then
            return;
         end if;

         Result.Activities_Checked := Result.Activities_Checked + 1;
         if String_Field (Activity, "type") /= "Create"
           or else Activity_Actor (Activity) /= Actor
         then
            return;
         end if;

         if Stabbypossum_JSON.Kind (Object_Value) = Stabbypossum_JSON.String_Value then
            declare
               URL : constant String := String'(Stabbypossum_JSON.Get (Object_Value));
            begin
               if URL = ""
                 or else Contains (Seen_URLs, URL)
                 or else Result.Linked_Fetches >= Max_Linked_Fetches
               then
                  return;
               end if;
               Seen_URLs.Append (URL);
               Result.Linked_Fetches := Result.Linked_Fetches + 1;
               Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
                 (Config, User, URL, Object_Value);
               Observe_Status (Status);
               if Classify_Status (Status) /= Fetch_OK then
                  return;
               end if;
            end;
         end if;

         if Stabbypossum_JSON.Kind (Object_Value) = Stabbypossum_JSON.Object_Value then
            declare
               ID : constant String := String_Field (Object_Value, "id");
            begin
               if not Contains (Seen_Object_IDs, ID)
                 and then Is_Authored_Content_Create
                   (Expected_Actor => Actor,
                    Activity_Type  => String_Field (Activity, "type"),
                    Activity_Actor => Activity_Actor (Activity),
                    Object_Type    => String_Field (Object_Value, "type"),
                    Object_ID      => ID,
                    Attributed_To  => Attribution (Object_Value))
               then
                  Seen_Object_IDs.Append (ID);
                  Count := Add_Qualifying_Post (Count);
               end if;
            end;
         end if;
      end Process_Activity;

      procedure Process_Link (Value : Stabbypossum_JSON.Value) is
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
            Remember_URL (String'(Stabbypossum_JSON.Get (Value)));
         elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value then
            Process_Document (Value);
         end if;
      end Process_Link;

      procedure Process_Items (Value : Stabbypossum_JSON.Value) is
      begin
         if Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.Array_Value then
            return;
         end if;

         declare
            Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Items) loop
               exit when Count = Required_Authored_Posts
                 or else Result.Activities_Checked >= Max_Activities_Checked;
               declare
                  Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
               begin
                  if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                     Remember_URL (String'(Stabbypossum_JSON.Get (Item)));
                  elsif Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value then
                     Process_Activity (Item);
                  end if;
               end;
            end loop;
         end;
      end Process_Items;

      procedure Process_Document (Document : Stabbypossum_JSON.Value) is
         Kind : constant String := String_Field (Document, "type");
      begin
         if Count = Required_Authored_Posts
           or else Stabbypossum_JSON.Kind (Document) /= Stabbypossum_JSON.Object_Value
         then
            return;
         elsif Kind = "Create" then
            Process_Activity (Document);
            return;
         elsif Result.Pages_Examined >= Max_Outbox_Pages then
            return;
         end if;

         Result.Pages_Examined := Result.Pages_Examined + 1;
         Process_Items (Field_Value (Document, "orderedItems"));
         Process_Items (Field_Value (Document, "items"));

         if Count < Required_Authored_Posts then
            Process_Link (Field_Value (Document, "first"));
            Process_Link (Field_Value (Document, "next"));
         end if;
      end Process_Document;

      Outbox : constant Stabbypossum_JSON.Value := Field_Value (Actor_Object, "outbox");
   begin
      if Actor = "" or else Stabbypossum_JSON.Kind (Actor_Object) /= Stabbypossum_JSON.Object_Value then
         Result.Decision := Insufficient;
         return Result;
      end if;

      Process_Link (Outbox);
      while Count < Required_Authored_Posts
        and then Next_URL <= Natural (Pending_URLs.Length)
        and then Result.Linked_Fetches < Max_Linked_Fetches
      loop
         declare
            URL      : constant String := Pending_URLs.Element (Next_URL);
            Document : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            Status   : Integer;
         begin
            Next_URL := Next_URL + 1;
            Result.Linked_Fetches := Result.Linked_Fetches + 1;
            Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
              (Config, User, URL, Document);
            Observe_Status (Status);
            if Classify_Status (Status) = Fetch_OK then
               Process_Document (Document);
            end if;
         end;
      end loop;

      Result.Authored_Posts := Natural (Count);
      Result.Decision := Decide (Count, Had_Transient);

      Stabbypossum_Log.Debug_XULF
        (Context => "follow.maturity",
         Event   => "evaluation-complete",
         Reason  =>
           (case Result.Decision is
              when Eligible => "required-authored-posts-found",
              when Insufficient => "authored-posts-below-threshold",
              when Retry => "outbox-transient-failure"),
         File    => "src/activitypub/stabbypossum_follow_maturity.adb",
         Line    => 286,
         Site    => "xulf-53dfa77b-216e-4ff2-a876-5850de388091",
         Extra   =>
           Stabbypossum_Log.Field ("action", "evaluate-follow-actor")
           & Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("actor", Actor)
           & Stabbypossum_Log.Field
             ("authored-posts", Result.Authored_Posts)
           & Stabbypossum_Log.Field
             ("required-posts", Required_Authored_Posts)
           & Stabbypossum_Log.Field ("pages", Result.Pages_Examined)
           & Stabbypossum_Log.Field
             ("activities-checked", Result.Activities_Checked)
           & Stabbypossum_Log.Field
             ("linked-fetches", Result.Linked_Fetches)
           & Stabbypossum_Log.Field ("last-status", Result.Last_Status)
           & Stabbypossum_Log.Field
             ("transient-failure", Boolean'Image (Had_Transient))
           & Stabbypossum_Log.Field
             ("retry", Boolean'Image (Result.Decision = Retry)),
         Required_Fields =>
           "action,uid,actor,authored-posts,required-posts,pages,"
           & "activities-checked,linked-fetches,last-status,"
           & "transient-failure,retry");
      return Result;
   exception
      when others =>
         Result.Authored_Posts := Natural (Count);
         Result.Decision := Retry;
         return Result;
   end Evaluate;
end Stabbypossum_Follow_Maturity;
