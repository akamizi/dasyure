with Dasyure_JSON_Boundary;
with Dasyure_JSON_Helpers;

package body Dasyure_ActivityPub_Boundary is
   use Ada.Strings.Unbounded;

   function Normalize
     (Check : Dasyure_JSON_Helpers.JSON_Check_Result)
      return Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result is
   begin
      return Dasyure_ActivityPub_Helpers.Normalize_Marshal_Result (Check);
   exception
      when others =>
         return (Status =>
                   Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Failed);
   end Normalize;

   function Marshal_Object
     (Object  : Dasyure_JSON.Value;
      Label   : String;
      Payload : out Unbounded_String)
      return Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result
   is
      pragma Unreferenced (Label);
      Result : Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result;
   begin
      Payload := Null_Unbounded_String;
      Result :=
        Normalize
          (Dasyure_JSON_Boundary.Marshal_Object (Object, Payload));

      if not Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Accepted
        (Result)
      then
         Payload := Null_Unbounded_String;
      end if;

      return Result;
   exception
      when others =>
         Payload := Null_Unbounded_String;
         return (Status =>
                   Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Failed);
   end Marshal_Object;

   function Marshal_Payload
     (Input   : String;
      Label   : String;
      Payload : out Unbounded_String)
      return Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result
   is
      Result : Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result;
   begin
      Payload := Null_Unbounded_String;
      Result :=
        Normalize
          (Dasyure_JSON_Boundary.Roundtrip_Payload (Input, Label, Payload));

      if not Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Accepted
        (Result)
      then
         Payload := Null_Unbounded_String;
      end if;

      return Result;
   exception
      when others =>
         Payload := Null_Unbounded_String;
         return (Status =>
                   Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Failed);
   end Marshal_Payload;
end Dasyure_ActivityPub_Boundary;
