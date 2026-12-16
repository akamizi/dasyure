with Ada.Strings.Unbounded;

with Dasyure_JSON;

with Dasyure_ActivityPub_Helpers;

package Dasyure_ActivityPub_Boundary is
   function Marshal_Object
     (Object  : Dasyure_JSON.Value;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result;

   function Marshal_Payload
     (Input   : String;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result;
end Dasyure_ActivityPub_Boundary;
