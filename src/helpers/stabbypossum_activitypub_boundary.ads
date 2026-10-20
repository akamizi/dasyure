with Ada.Strings.Unbounded;

with Stabbypossum_JSON;

with Stabbypossum_ActivityPub_Helpers;

package Stabbypossum_ActivityPub_Boundary is
   function Marshal_Object
     (Object  : Stabbypossum_JSON.Value;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Result;

   function Marshal_Payload
     (Input   : String;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Result;
end Stabbypossum_ActivityPub_Boundary;
