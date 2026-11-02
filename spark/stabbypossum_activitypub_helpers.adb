package body Stabbypossum_ActivityPub_Helpers
  with SPARK_Mode
is
   function ActivityPub_Marshal_Accepted
     (Result : ActivityPub_Marshal_Result) return Boolean is
   begin
      return Result.Status = ActivityPub_Marshal_OK;
   end ActivityPub_Marshal_Accepted;

   function Normalize_Marshal_Result
     (JSON_Result : Stabbypossum_JSON_Helpers.JSON_Check_Result)
      return ActivityPub_Marshal_Result
   is
   begin
      if Stabbypossum_JSON_Helpers.JSON_Accepted (JSON_Result) then
         return (Status => ActivityPub_Marshal_OK);
      end if;

      return (Status => ActivityPub_Marshal_Failed);
   end Normalize_Marshal_Result;

   function Is_Known_Activity_Type (Value : String) return Boolean is
   begin
      if Value'Length = 0 or else Value'Length > Max_Type_Length then
         return False;
      end if;

      return Value = "Accept"
        or else Value = "Add"
        or else Value = "Announce"
        or else Value = "Block"
        or else Value = "Create"
        or else Value = "Delete"
        or else Value = "Dislike"
        or else Value = "EmojiReact"
        or else Value = "Flag"
        or else Value = "Follow"
        or else Value = "Ignore"
        or else Value = "Invite"
        or else Value = "Join"
        or else Value = "Leave"
        or else Value = "Like"
        or else Value = "Listen"
        or else Value = "Move"
        or else Value = "Offer"
        or else Value = "Question"
        or else Value = "Read"
        or else Value = "Reject"
        or else Value = "Remove"
        or else Value = "TentativeAccept"
        or else Value = "TentativeReject"
        or else Value = "Travel"
        or else Value = "Undo"
        or else Value = "Update"
        or else Value = "View";
   end Is_Known_Activity_Type;

   function Is_Known_Object_Type (Value : String) return Boolean is
   begin
      if Value'Length = 0 or else Value'Length > Max_Type_Length then
         return False;
      end if;

      return Value = "Application"
        or else Value = "Article"
        or else Value = "Audio"
        or else Value = "Collection"
        or else Value = "CollectionPage"
        or else Value = "Document"
        or else Value = "Event"
        or else Value = "Group"
        or else Value = "Image"
        or else Value = "Link"
        or else Value = "Mention"
        or else Value = "Note"
        or else Value = "OrderedCollection"
        or else Value = "OrderedCollectionPage"
        or else Value = "Organization"
        or else Value = "Page"
        or else Value = "Person"
        or else Value = "Place"
        or else Value = "Profile"
        or else Value = "PropertyValue"
        or else Value = "Relationship"
        or else Value = "Service"
        or else Value = "Tombstone"
        or else Value = "Video";
   end Is_Known_Object_Type;

   function Is_Known_Type (Value : String) return Boolean is
   begin
      return Is_Known_Activity_Type (Value)
        or else Is_Known_Object_Type (Value);
   end Is_Known_Type;

   function Is_Safe_Actor_Or_ID_URI (Value : String) return Boolean is
   begin
      return Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (Value);
   end Is_Safe_Actor_Or_ID_URI;

   function Owns_Object_ID
     (Actor : String; Object_ID : String) return Boolean is
   begin
      if Actor'Length = 0 or else Object_ID'Length <= Actor'Length then
         return False;
      end if;

      return Object_ID (Object_ID'First .. Object_ID'First + Actor'Length - 1)
               = Actor
        and then Object_ID (Object_ID'First + Actor'Length) = '/';
   end Owns_Object_ID;

   function Parse_Interaction_Action
     (Value : String) return Interaction_Action is
   begin
      if Value = "Follow" then
         return Interaction_Follow;
      elsif Value = "Like" then
         return Interaction_Like;
      elsif Value = "Boost" or else Value = "Announce" then
         return Interaction_Boost;
      elsif Value = "Dislike" then
         return Interaction_Dislike;
      else
         return Interaction_Invalid;
      end if;
   end Parse_Interaction_Action;

   function Activity_Requires_Object (Type_Name : String) return Boolean is
   begin
      return Type_Name = "Accept"
        or else Type_Name = "Add"
        or else Type_Name = "Announce"
        or else Type_Name = "Block"
        or else Type_Name = "Create"
        or else Type_Name = "Delete"
        or else Type_Name = "Dislike"
        or else Type_Name = "EmojiReact"
        or else Type_Name = "Flag"
        or else Type_Name = "Follow"
        or else Type_Name = "Ignore"
        or else Type_Name = "Invite"
        or else Type_Name = "Join"
        or else Type_Name = "Leave"
        or else Type_Name = "Like"
        or else Type_Name = "Listen"
        or else Type_Name = "Move"
        or else Type_Name = "Offer"
        or else Type_Name = "Question"
        or else Type_Name = "Read"
        or else Type_Name = "Reject"
        or else Type_Name = "Remove"
        or else Type_Name = "TentativeAccept"
        or else Type_Name = "TentativeReject"
        or else Type_Name = "Travel"
        or else Type_Name = "Undo"
        or else Type_Name = "Update"
        or else Type_Name = "View";
   end Activity_Requires_Object;

   function Activity_Requires_Target (Type_Name : String) return Boolean is
   begin
      return Type_Name = "Add"
        or else Type_Name = "Move"
        or else Type_Name = "Remove";
   end Activity_Requires_Target;

   function Has_Required_Activity_Fields
     (Type_Name      : String;
      Actor          : String;
      ID             : String;
      Object_Present : Boolean;
      Target_Present : Boolean) return Boolean
   is
   begin
      if not Is_Known_Activity_Type (Type_Name) then
         return False;
      end if;

      if not Is_Safe_Actor_Or_ID_URI (Actor)
        or else not Is_Safe_Actor_Or_ID_URI (ID)
      then
         return False;
      end if;

      if Activity_Requires_Object (Type_Name) and then not Object_Present then
         return False;
      end if;

      if Activity_Requires_Target (Type_Name) and then not Target_Present then
         return False;
      end if;

      return True;
   end Has_Required_Activity_Fields;
end Stabbypossum_ActivityPub_Helpers;
