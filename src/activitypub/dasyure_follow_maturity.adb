with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Unbounded;


with Dasyure_Log;
with Dasyure_S2S_HTTP;

package body Dasyure_Follow_Maturity is
   use type Dasyure_JSON.Value_Kind;
   use Ada.Strings.Unbounded;
   use Dasyure_JSON;
   use type Dasyure_Follow_Maturity_Helpers.Fetch_Disposition;
   use type Dasyure_Follow_Maturity_Helpers.Maturity_Decision;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   function Evaluate
     (Config       : Dasyure_Server_Config.Server_Config;
      User         : Dasyure_Storage.User;
      Actor        : String;
      Actor_Object : Dasyure_JSON.Value) return Evaluation_Result
   is
      use Dasyure_Follow_Maturity_Helpers;

      Result            : Evaluation_Result;
      Count             : Authored_Post_Count := 0;
      Pending_URLs      : String_Vectors.Vector;
      Seen_URLs         : String_Vectors.Vector;
      Seen_Object_IDs   : String_Vectors.Vector;
      Next_URL          : Positive := 1;
      Had_Transient     : Boolean := False;


      function Field_Value (Object : Dasyure_JSON.Value; Name : String) return Dasyure_JSON.Value
        renames Dasyure_JSON.Optional_Field;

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

      function Attribution (Object : Dasyure_JSON.Value) return String is
         Value : constant Dasyure_JSON.Value := Field_Value (Object, "attributedTo");
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            return String'(Dasyure_JSON.Get (Value));
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
            return String_Field (Value, "id");
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
            declare
               Values : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
            begin
               for Index in 1 .. Length (Values) loop
                  declare
                     Item : constant Dasyure_JSON.Value := Get (Values, Index);
                     ID   : constant String :=
                       (if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                        then String'(Dasyure_JSON.Get (Item))
                        elsif Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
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

      function Activity_Actor (Activity : Dasyure_JSON.Value) return String is
         Value : constant Dasyure_JSON.Value := Field_Value (Activity, "actor");
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            return String'(Dasyure_JSON.Get (Value));
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
            return String_Field (Value, "id");
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
            declare
               Values : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
            begin
               for Index in 1 .. Length (Values) loop
                  declare
                     Item : constant Dasyure_JSON.Value := Get (Values, Index);
                     ID   : constant String :=
                       (if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                        then String'(Dasyure_JSON.Get (Item))
                        elsif Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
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

      procedure Process_Document (Document : Dasyure_JSON.Value);

      procedure Process_Activity (Activity : Dasyure_JSON.Value) is
         Object_Value : Dasyure_JSON.Value := Field_Value (Activity, "object");
         Status       : Integer := 0;
      begin
         if Count = Required_Authored_Posts
           or else Result.Activities_Checked >= Max_Activities_Checked
           or else Dasyure_JSON.Kind (Activity) /= Dasyure_JSON.Object_Value
         then
            return;
         end if;

         Result.Activities_Checked := Result.Activities_Checked + 1;
         if String_Field (Activity, "type") /= "Create"
           or else Activity_Actor (Activity) /= Actor
         then
            return;
         end if;

         if Dasyure_JSON.Kind (Object_Value) = Dasyure_JSON.String_Value then
            declare
               URL : constant String := String'(Dasyure_JSON.Get (Object_Value));
            begin
               if URL = ""
                 or else Contains (Seen_URLs, URL)
                 or else Result.Linked_Fetches >= Max_Linked_Fetches
               then
                  return;
               end if;
               Seen_URLs.Append (URL);
               Result.Linked_Fetches := Result.Linked_Fetches + 1;
               Status := Dasyure_S2S_HTTP.ActivityPub_Request
                 (Config, User, URL, Object_Value);
               Observe_Status (Status);
               if Classify_Status (Status) /= Fetch_OK then
                  return;
               end if;
            end;
         end if;

         if Dasyure_JSON.Kind (Object_Value) = Dasyure_JSON.Object_Value then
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

      procedure Process_Link (Value : Dasyure_JSON.Value) is
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            Remember_URL (String'(Dasyure_JSON.Get (Value)));
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
            Process_Document (Value);
         end if;
      end Process_Link;

      procedure Process_Items (Value : Dasyure_JSON.Value) is
      begin
         if Dasyure_JSON.Kind (Value) /= Dasyure_JSON.Array_Value then
            return;
         end if;

         declare
            Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Items) loop
               exit when Count = Required_Authored_Posts
                 or else Result.Activities_Checked >= Max_Activities_Checked;
               declare
                  Item : constant Dasyure_JSON.Value := Get (Items, Index);
               begin
                  if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
                     Remember_URL (String'(Dasyure_JSON.Get (Item)));
                  elsif Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value then
                     Process_Activity (Item);
                  end if;
               end;
            end loop;
         end;
      end Process_Items;

      procedure Process_Document (Document : Dasyure_JSON.Value) is
         Kind : constant String := String_Field (Document, "type");
      begin
         if Count = Required_Authored_Posts
           or else Dasyure_JSON.Kind (Document) /= Dasyure_JSON.Object_Value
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

      Outbox : constant Dasyure_JSON.Value := Field_Value (Actor_Object, "outbox");
   begin
      if Actor = "" or else Dasyure_JSON.Kind (Actor_Object) /= Dasyure_JSON.Object_Value then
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
            Document : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Status   : Integer;
         begin
            Next_URL := Next_URL + 1;
            Result.Linked_Fetches := Result.Linked_Fetches + 1;
            Status := Dasyure_S2S_HTTP.ActivityPub_Request
              (Config, User, URL, Document);
            Observe_Status (Status);
            if Classify_Status (Status) = Fetch_OK then
               Process_Document (Document);
            end if;
         end;
      end loop;

      Result.Authored_Posts := Natural (Count);
      Result.Decision := Decide (Count, Had_Transient);

      Dasyure_Log.Debug_XULF
        (Context => "follow.maturity",
         Event   => "evaluation-complete",
         Reason  =>
           (case Result.Decision is
              when Eligible => "required-authored-posts-found",
              when Insufficient => "authored-posts-below-threshold",
              when Retry => "outbox-transient-failure"),
         File    => "src/activitypub/dasyure_follow_maturity.adb",
         Line    => 286,
         Site    => "xulf-53dfa77b-216e-4ff2-a876-5850de388091",
         Extra   =>
           Dasyure_Log.Field ("action", "evaluate-follow-actor")
           & Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field ("actor", Actor)
           & Dasyure_Log.Field
             ("authored-posts", Result.Authored_Posts)
           & Dasyure_Log.Field
             ("required-posts", Required_Authored_Posts)
           & Dasyure_Log.Field ("pages", Result.Pages_Examined)
           & Dasyure_Log.Field
             ("activities-checked", Result.Activities_Checked)
           & Dasyure_Log.Field
             ("linked-fetches", Result.Linked_Fetches)
           & Dasyure_Log.Field ("last-status", Result.Last_Status)
           & Dasyure_Log.Field
             ("transient-failure", Boolean'Image (Had_Transient))
           & Dasyure_Log.Field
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
end Dasyure_Follow_Maturity;
