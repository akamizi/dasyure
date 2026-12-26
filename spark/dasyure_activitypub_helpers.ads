with Dasyure_HTTP_Out_Helpers;
with Dasyure_JSON_Helpers;

package Dasyure_ActivityPub_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Type_Length : constant Natural := 64;

   type ActivityPub_Marshal_Status is
     (ActivityPub_Marshal_OK,
      ActivityPub_Marshal_Failed);

   type ActivityPub_Marshal_Result is record
      Status : ActivityPub_Marshal_Status;
   end record;

   function ActivityPub_Marshal_Accepted
     (Result : ActivityPub_Marshal_Result) return Boolean
     with
       Global => null,
       Post =>
         ActivityPub_Marshal_Accepted'Result =
           (Result.Status = ActivityPub_Marshal_OK);

   function Normalize_Marshal_Result
     (JSON_Result : Dasyure_JSON_Helpers.JSON_Check_Result)
      return ActivityPub_Marshal_Result
     with
       Global => null,
       Post =>
         (if Dasyure_JSON_Helpers.JSON_Accepted (JSON_Result) then
             Normalize_Marshal_Result'Result.Status =
               ActivityPub_Marshal_OK
          else Normalize_Marshal_Result'Result.Status =
               ActivityPub_Marshal_Failed);

   function Is_Known_Activity_Type (Value : String) return Boolean
     with Global => null;

   function Is_Known_Object_Type (Value : String) return Boolean
     with Global => null;

   --  A post: what a timeline shows and a boost, a reply or a delete is
   --  about.  A Page, Lemmy's post, is one.
   function Is_Post_Type (Value : String) return Boolean is
     (Value in "Note" | "Page" | "Article" | "Question" | "Audio"
        | "Video" | "Event")
     with Global => null;

   function Is_Known_Type (Value : String) return Boolean
     with Global => null,
     Post =>
       Is_Known_Type'Result =
         (Is_Known_Activity_Type (Value)
          or else Is_Known_Object_Type (Value));

   function Is_Safe_Actor_Or_ID_URI (Value : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Safe_Actor_Or_ID_URI'Result then
            Dasyure_HTTP_Out_Helpers.Is_Safe_Remote_URL (Value));

   function Owns_Object_ID
     (Actor : String; Object_ID : String) return Boolean
     with
       Global => null,
       Post =>
         Owns_Object_ID'Result =
           (Actor'Length > 0
            and then Object_ID'Length > Actor'Length
            and then Object_ID
              (Object_ID'First .. Object_ID'First + Actor'Length - 1)
              = Actor
            and then Object_ID (Object_ID'First + Actor'Length) = '/');

   type Interaction_Action is
     (Interaction_Follow, Interaction_Like, Interaction_Boost,
      Interaction_Dislike, Interaction_Invalid);

   function Parse_Interaction_Action
     (Value : String) return Interaction_Action
     with
       Global => null,
       Post =>
         (case Parse_Interaction_Action'Result is
            when Interaction_Follow  => Value = "Follow",
            when Interaction_Like    => Value = "Like",
            when Interaction_Boost   =>
              Value = "Boost" or else Value = "Announce",
            when Interaction_Dislike => Value = "Dislike",
            when Interaction_Invalid =>
              Value /= "Follow" and then Value /= "Like"
              and then Value /= "Boost" and then Value /= "Announce"
              and then Value /= "Dislike");

   function Activity_Requires_Object (Type_Name : String) return Boolean
     with Global => null;

   function Activity_Requires_Target (Type_Name : String) return Boolean
     with Global => null;

   function Has_Required_Activity_Fields
     (Type_Name      : String;
      Actor          : String;
      ID             : String;
      Object_Present : Boolean;
      Target_Present : Boolean) return Boolean
     with Global => null;
end Dasyure_ActivityPub_Helpers;
