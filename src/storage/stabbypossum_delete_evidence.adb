with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Storage;

package body Stabbypossum_Delete_Evidence is
   use type Stabbypossum_JSON.Value_Kind;


   function Owner_Of (Object : Stabbypossum_JSON.Value) return String is
      Attributed : constant String := String_Field (Object, "attributedTo");
   begin
      return
        (if Attributed /= ""
         then Attributed
         else String_Field (Object, "actor"));
   end Owner_Of;

   procedure Probe
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : out Stabbypossum_JSON.Value;
      State  : out Evidence_State)
   is
      Read_OK : Boolean := False;
      Path_Status : Stabbypossum_Storage.Object_Probe_Status :=
        Stabbypossum_Storage.Object_Indeterminate;
      Deleted : Boolean := False;
   begin
      Object := Stabbypossum_JSON.Create_Null;
      if ID /= "" then
         Read_OK := Stabbypossum_Storage.Get_Object (Config, ID, Object);
         if Read_OK then
            Path_Status := Stabbypossum_Storage.Object_Present;
            Deleted := String_Field (Object, "type") = "Tombstone";
         else
            Path_Status := Stabbypossum_Storage.Probe_Object (Config, ID);
         end if;
      end if;
      State := Stabbypossum_Delete_Evidence_Helpers.Classify_Evidence
        (Read_Succeeded      => Read_OK,
         Storage_Path_Status => Path_Status,
         Object_Is_Tombstone => Deleted);
   exception
      when others =>
         Object := Stabbypossum_JSON.Create_Null;
         State := Evidence_Lookup_Error;
   end Probe;

   function Mark_Deleted
     (Config       : Stabbypossum_Server_Config.Server_Config;
      ID           : String;
      Existing     : Stabbypossum_JSON.Value;
      Owner        : String;
      Deleted_At   : String;
      Mutation_Key : String) return Boolean
   is
      Tombstone : Stabbypossum_JSON.Value := Create_Object;
      Existing_ID : constant String := String_Field (Existing, "id");
      Existing_Type : constant String := String_Field (Existing, "type");
   begin
      if ID = ""
        or else Stabbypossum_JSON.Kind (Existing) /= Stabbypossum_JSON.Object_Value
        or else Existing_ID /= ID
        or else Existing_Type = ""
        or else Existing_Type = "Tombstone"
        or else Owner = ""
        or else Owner_Of (Existing) /= Owner
        or else Deleted_At = ""
        or else Mutation_Key = ""
      then
         return False;
      end if;

      Stabbypossum_JSON.Set_Field (Tombstone, "id", ID);
      Tombstone := Stabbypossum_JSON.With_Field (Tombstone, "type", Stabbypossum_JSON.Create ("Tombstone"));
      Stabbypossum_JSON.Set_Field (Tombstone, "formerType", Existing_Type);
      Stabbypossum_JSON.Set_Field (Tombstone, "attributedTo", Owner);
      Stabbypossum_JSON.Set_Field (Tombstone, "deleted", Deleted_At);
      Stabbypossum_JSON.Set_Field (Tombstone, "instanceMutationKey", Mutation_Key);
      return Stabbypossum_Storage.Overwrite_Object_Durable
        (Config, ID, Tombstone);
   exception
      when others =>
         return False;
   end Mark_Deleted;

end Stabbypossum_Delete_Evidence;
